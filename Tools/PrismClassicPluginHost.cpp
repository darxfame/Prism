#include <algorithm>
#include <charconv>
#include <cctype>
#include <cstdint>
#include <cstring>
#include <dlfcn.h>
#include <fcntl.h>
#include <pthread.h>
#include <sandbox.h>
#include <sys/resource.h>
#include <string>
#include <string_view>
#include <sys/stat.h>
#include <unistd.h>

// Classic's NppPluginInterfaceMac ABI, limited to synchronous UTF-8 text commands.
// Enter a deny-by-default macOS sandbox before loading any plugin code.
namespace {
using SendMessage = intptr_t (*)(uintptr_t, uint32_t, uintptr_t, intptr_t);
struct NppData {
    uintptr_t host, primary, secondary;
    SendMessage send;
};
struct ShortcutKey;
struct FuncItem {
    char name[64];
    void (*invoke)();
    int id;
    bool checked;
    ShortcutKey *shortcut;
};

constexpr size_t inputLimit = 1024 * 1024;
constexpr size_t outputLimit = 4 * inputLimit;
constexpr uintptr_t hostHandle = 1, editorHandle = 2;
enum Npp : uint32_t {
    currentScintilla = 2028, setLanguage = 2030, setStatusBar = 2048,
    pluginsConfigDir = 2070, fullCurrentPath = 4025
};
enum Sci : uint32_t {
    getLength = 2006, currentPos = 2008, selectAll = 2013, eolMode = 2030, getTextRangeFull = 2039,
    beginUndoAction = 2078, endUndoAction = 2079, startSel = 2143, endSel = 2145,
    setSel = 2160, getSelText = 2161, scrollCaret = 2169, replaceSel = 2170,
    setText = 2181, getText = 2182, getTextLength = 2183,
    setTargetStart = 2190, setTargetEnd = 2192, replaceTarget = 2194,
    getSelections = 2570, getSelectionNStart = 2585, getSelectionNEnd = 2587, deleteRange = 2645
};

int openFile(const std::string &path, int flags) {
    return open(path.c_str(), flags | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK, 0600);
}

bool put(const std::string &path, std::string_view text) {
    const int fd = openFile(path, O_WRONLY | O_CREAT | O_EXCL);
    if (fd < 0) return false;
    bool ok = true;
    while (!text.empty()) {
        const auto n = write(fd, text.data(), text.size());
        if (n <= 0) { ok = false; break; }
        text.remove_prefix(static_cast<size_t>(n));
    }
    return close(fd) == 0 && ok;
}

bool isolate(const std::string &scratch) {
    std::string path;
    for (unsigned char ch : scratch) {
        if (ch < 32 || ch == 127) return false;
        if (ch == '"' || ch == '\\') path += '\\';
        path += static_cast<char>(ch);
    }
    const std::string systemPaths = R"(
        (subpath "/System/Library")
        (subpath "/usr/lib")
        (subpath "/private/var/db/dyld")
        (subpath "/System/Volumes/Preboot/Cryptexes/OS")
    )";
    const std::string profile = "(version 1)(deny default)(allow sysctl-read)"
        "(allow file-read* (subpath \"" + path + "\")" + systemPaths + ")"
        "(allow file-map-executable (literal \"" + path + "/plugin.dylib\")" + systemPaths + ")"
        "(allow file-write* (subpath \"" + path + "\"))";
    const rlimit fileLimit = { 8 * outputLimit, 8 * outputLimit };
    if (setrlimit(RLIMIT_FSIZE, &fileLimit) != 0) return false;
    char *error = nullptr;
    #pragma clang diagnostic push
    #pragma clang diagnostic ignored "-Wdeprecated-declarations"
    const bool ok = sandbox_init(profile.c_str(), 0, &error) == 0;
    if (error) sandbox_free_error(error);
    #pragma clang diagnostic pop
    return ok;
}

bool readInput(const std::string &path, std::string &text) {
    const int fd = openFile(path, O_RDONLY);
    if (fd < 0) return false;
    struct stat status {};
    bool ok = fstat(fd, &status) == 0 && S_ISREG(status.st_mode)
        && status.st_size >= 0 && static_cast<uintmax_t>(status.st_size) <= inputLimit;
    char chunk[16384];
    while (ok) {
        const auto n = read(fd, chunk, sizeof chunk);
        if (n == 0) break;
        if (n < 0 || static_cast<size_t>(n) > inputLimit - text.size()) { ok = false; break; }
        text.append(chunk, static_cast<size_t>(n));
    }
    close(fd);
    return ok && text.find('\0') == std::string::npos;
}

// Accept a single end-of-line mode for Reverse Lines. The upstream CRLF
// algorithm assumes every LF is preceded by CR; mixed streams don't satisfy it.
int lineMode(std::string_view text) {
    int mode = -1;
    for (size_t i = 0; i < text.size(); ++i) {
        int found;
        if (text[i] == '\n') found = 2;
        else if (text[i] == '\r') {
            if (i + 1 < text.size() && text[i + 1] == '\n') { ++i; found = 0; }
            else found = 1;
        } else continue;
        if (mode >= 0 && mode != found) return -1;
        mode = found;
    }
    return mode < 0 ? 2 : mode;
}

struct TextRangeFull {
    intptr_t first, last;
    char *result;
};

struct Host {
    std::string config, text;
    bool json = false;
    size_t anchor = 0, caret = 0, targetStart = 0, targetEnd = 0;
    uint32_t unsupported = 0;
    int eol = 2;
    bool oversized = false;

    size_t from() const { return std::min(anchor, caret); }
    size_t to() const { return std::max(anchor, caret); }
    size_t pos(uintptr_t value) const { return std::min(value, text.size()); }
    intptr_t replace(size_t first, size_t last, const char *input, size_t length) {
        if (!input || length > outputLimit - (text.size() - (last - first))) {
            oversized = true;
            return 0;
        }
        // Take a separate copy before a possible resize of the host buffer.
        text.replace(first, last - first, std::string(input, length));
        return static_cast<intptr_t>(length);
    }

    intptr_t message(uintptr_t handle, uint32_t msg, uintptr_t w, intptr_t l) {
        if (handle == hostHandle && msg == currentScintilla && l) {
            *reinterpret_cast<int *>(l) = 0;
            return 0;
        }
        if (handle == hostHandle && msg == pluginsConfigDir) {
            if (!l) return static_cast<intptr_t>(config.size());
            const size_t limit = w == 0 ? 1024 : w;
            const size_t written = std::min(config.size(), limit - 1);
            auto out = reinterpret_cast<char *>(l);
            std::memcpy(out, config.data(), written);
            out[written] = '\0';
            return static_cast<intptr_t>(written);
        }
        if (json && handle == hostHandle) {
            if (msg == setLanguage || msg == setStatusBar) return 1;
            if (msg == fullCurrentPath && w && l) {
                const auto path = config + "/document.json"; // Synthetic name, not a document path from Prism.
                if (path.size() >= w) return 0;
                std::memcpy(reinterpret_cast<char *>(l), path.c_str(), path.size() + 1);
                return 1;
            }
        }
        if (json && handle == editorHandle) {
            switch (msg) {
            case getLength: return static_cast<intptr_t>(text.size());
            case getSelections: return 1;
            case getSelectionNStart: case getSelectionNEnd: return static_cast<intptr_t>(caret);
            case beginUndoAction: case endUndoAction: case scrollCaret: return 0;
            case getText: {
                if (!w || !l) return 0;
                const auto size = std::min(w - 1, text.size());
                auto dst = reinterpret_cast<char *>(l);
                std::memcpy(dst, text.data(), size);
                dst[size] = '\0';
                return static_cast<intptr_t>(size);
            }
            case setText: {
                if (!l) return 0;
                const auto input = reinterpret_cast<const char *>(l);
                replace(0, text.size(), input, strnlen(input, outputLimit + 1));
                anchor = caret = pos(caret);
                return 0;
            }
            case getTextRangeFull: {
                if (!l) return 0;
                const auto &range = *reinterpret_cast<const TextRangeFull *>(l);
                if (!range.result || range.first < 0 || range.last < range.first) return 0;
                const auto first = pos(static_cast<uintptr_t>(range.first));
                const auto size = pos(static_cast<uintptr_t>(range.last)) - first;
                std::memcpy(range.result, text.data() + first, size);
                range.result[size] = '\0';
                return static_cast<intptr_t>(size);
            }
            case deleteRange: {
                const auto start = pos(w);
                const auto size = l > 0 ? std::min(static_cast<size_t>(l), text.size() - start) : 0;
                text.erase(start, size);
                anchor = caret = pos(caret);
                return 0;
            }
            }
        }
        if (handle == editorHandle) {
            switch (msg) {
            case currentPos: return static_cast<intptr_t>(caret);
            case selectAll: anchor = 0; caret = text.size(); return 0;
            case eolMode: return eol;
            case startSel: return static_cast<intptr_t>(from());
            case endSel: return static_cast<intptr_t>(to());
            case setSel:
                caret = l < 0 ? text.size() : pos(static_cast<uintptr_t>(l));
                anchor = static_cast<intptr_t>(w) < 0 ? caret : pos(w);
                return 0;
            case getSelText: {
                const size_t length = to() - from();
                if (l) {
                    auto out = reinterpret_cast<char *>(l);
                    std::memcpy(out, text.data() + from(), length);
                    out[length] = '\0';
                }
                return static_cast<intptr_t>(length + 1);
            }
            case replaceSel: {
                if (!l) return 0;
                const auto input = reinterpret_cast<const char *>(l);
                const size_t first = from();
                const auto length = replace(first, to(), input, strnlen(input, outputLimit + 1));
                anchor = caret = first + static_cast<size_t>(length);
                return 0;
            }
            case getTextLength: return static_cast<intptr_t>(text.size());
            case setTargetStart: targetStart = pos(w); return 0;
            case setTargetEnd: targetEnd = pos(w); return 0;
            case replaceTarget: {
                if (!l) return 0;
                const auto input = reinterpret_cast<const char *>(l);
                const size_t length = static_cast<intptr_t>(w) < 0 ? strnlen(input, outputLimit + 1) : w;
                const size_t first = pos(std::min(targetStart, targetEnd));
                const size_t last = pos(std::max(targetStart, targetEnd));
                const auto used = replace(first, last, input, length);
                targetStart = first;
                targetEnd = first + static_cast<size_t>(used);
                anchor = pos(anchor);
                caret = pos(caret);
                return used;
            }
            }
        }
        if (!unsupported) unsupported = msg;
        return 0;
    }
};

Host *activeHost = nullptr;

intptr_t dispatchMessage(uintptr_t handle, uint32_t msg, uintptr_t w, intptr_t l) {
    return pthread_main_np() && activeHost ? activeHost->message(handle, msg, w, l) : 0;
}

struct CompatibleCommand {
    int index;
    std::string_view label;
};

constexpr CompatibleCommand urlCommands[] = {{1, "Encode URL"}, {2, "Decode URL"}};
constexpr CompatibleCommand jsonCommands[] = {
    {1, "Pretty-print current JSON file"}, {2, "Compress current JSON file"}
};
constexpr CompatibleCommand reverseCommands[] = {{0, "Selection"}, {1, "Document"}};
}

int main(int argc, char **argv) {
    if (argc < 4) return 2;
    const std::string_view mode = argv[2];
    const bool list = mode == "--list";
    if ((list && argc != 4) || (!list && (mode != "--run" || argc != 5))) return 2;
    const std::string library = argv[1], scratch = argv[3];
    struct stat file {}, directory {};
    if (scratch.empty() || scratch.front() != '/' || scratch.size() > 900
        || lstat(scratch.c_str(), &directory) != 0 || !S_ISDIR(directory.st_mode)
        || directory.st_uid != getuid() || (directory.st_mode & 0077) != 0) return 2;
    const auto fail = [&](std::string_view error) {
        put(scratch + "/error", error);
        return 1;
    };
    if (library != scratch + "/plugin.dylib" || lstat(library.c_str(), &file) != 0
        || !S_ISREG(file.st_mode) || file.st_uid != getuid()) return fail("invalid_library");
    if (!isolate(scratch)) return fail("sandbox_failed");

    Host host;
    host.config = scratch;
    if (!list && !readInput(scratch + "/input", host.text)) return fail("invalid_input");
    host.caret = host.text.size();
    alarm(8);
    auto binary = dlopen(library.c_str(), RTLD_NOW | RTLD_LOCAL | RTLD_FIRST);
    if (!binary) return fail("load_failed");
    const auto getName = reinterpret_cast<const char *(*)()>(dlsym(binary, "getName"));
    const auto setInfo = reinterpret_cast<void (*)(NppData)>(dlsym(binary, "setInfo"));
    const auto getFuncs = reinterpret_cast<FuncItem *(*)(int *)>(dlsym(binary, "getFuncsArray"));
    if (!getName || !setInfo || !getFuncs || !dlsym(binary, "beNotified") || !dlsym(binary, "messageProc"))
        return fail("not_classic_abi");

    const char *name = getName();
    if (!name) return fail("unsupported_plugin");
    const std::string_view pluginName(name, strnlen(name, 128));
    const CompatibleCommand *commands;
    size_t commandCount;
    const bool isURL = pluginName == "URL Plugin";
    if (isURL) {
        commands = urlCommands;
        commandCount = std::size(urlCommands);
        if (!put(scratch + "/URLPlugin.json", R"({"encode":{"replaceInSameFile":true},"decode":{"replaceInSameFile":true}})"))
            return fail("config_failed");
    } else if (pluginName == "JsonTools") {
        commands = jsonCommands;
        commandCount = std::size(jsonCommands);
        host.json = true;
        const auto config = scratch + "/JsonTools";
        if (mkdir(config.c_str(), 0700) != 0 ||
            !put(config + "/JsonTools.ini",
                 "sort_keys=false\noffer_to_show_lint=false\nminimal_whitespace_compression=true\n"))
            return fail("config_failed");
    } else if (pluginName == "Reverse Lines") {
        commands = reverseCommands;
        commandCount = std::size(reverseCommands);
        host.eol = lineMode(host.text);
        if (host.eol < 0) return fail("mixed_line_endings");
    } else return fail("unsupported_plugin");

    activeHost = &host;
    setInfo({hostHandle, editorHandle, 0, dispatchMessage});
    int count = 0;
    const auto table = getFuncs(&count);
    if (!table || count < 0 || count > 128) return fail("invalid_command_list");

    int requested = -1;
    if (!list) {
        const std::string_view raw = argv[4];
        const auto parsed = std::from_chars(raw.begin(), raw.end(), requested);
        if (parsed.ec != std::errc{} || parsed.ptr != raw.end()) return fail("invalid_command");
    }
    std::string result;
    for (size_t i = 0; i < commandCount; ++i) {
        const auto &command = commands[i];
        if (command.index >= count) continue;
        const auto &entry = table[command.index];
        const std::string_view label(entry.name, strnlen(entry.name, sizeof entry.name));
        if (!entry.invoke || label != command.label) continue;
        if (list) {
            result += std::to_string(command.index) + "\t";
            result += label;
            result += '\n';
        } else if (command.index == requested) {
            host.unsupported = 0;
            bool needsPlugin = !host.text.empty();
            if (isURL && requested == 1) {
                // The plugin opens a modal on no-op. Avoid invoking UI for plain unreserved text.
                needsPlugin = std::any_of(host.text.begin(), host.text.end(), [](unsigned char ch) {
                    return !std::isalnum(ch) && std::string_view("-_.~&=+").find(ch) == std::string_view::npos;
                });
            } else if (isURL && requested == 2) {
                needsPlugin = host.text.find_first_of("+%") != std::string::npos;
                // The plugin returns a NUL-terminated buffer. Reject malformed escapes
                // and encoded NUL rather than passing corrupt/truncated text to Prism.
                for (size_t i = 0; i < host.text.size(); ++i) {
                    if (host.text[i] != '%') continue;
                    if (i + 2 >= host.text.size()
                        || !std::isxdigit(static_cast<unsigned char>(host.text[i + 1]))
                        || !std::isxdigit(static_cast<unsigned char>(host.text[i + 2]))
                        || (host.text[i + 1] == '0' && host.text[i + 2] == '0'))
                        return fail("invalid_url_escape");
                    i += 2;
                }
            }
            if (needsPlugin) entry.invoke();
            if (host.unsupported) return fail("unsupported_message:" + std::to_string(host.unsupported));
            if (host.oversized) return fail("output_too_large");
            return put(scratch + "/output", host.text) ? 0 : fail("output_failed");
        }
    }
    if (!list || result.empty()) return fail("invalid_command");
    return put(scratch + "/output", result) ? 0 : fail("output_failed");
}
