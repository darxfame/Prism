"use strict";

const fs = require("node:fs/promises");
const path = require("node:path");
const os = require("node:os");
const { randomUUID } = require("node:crypto");
const { spawn } = require("node:child_process");

const textLimit = 4 * 1024 * 1024;
const diagramLimit = 256 * 1024;

async function readFile(file, limit) {
    // Check special files before and after open, and bound the read independently of stat.
    const options = require("node:fs").constants;
    const before = await fs.lstat(file);
    if (!before.isFile() || before.size > limit) throw new Error("Недоступный или слишком большой файл.");
    const fd = await fs.open(file, options.O_RDONLY | (options.O_NOFOLLOW || 0) | (options.O_NONBLOCK || 0));
    try {
        const stat = await fd.stat();
        if (!stat.isFile() || stat.size > limit || stat.ino !== before.ino || stat.dev !== before.dev) {
            throw new Error("Файл изменился или превышает допустимый размер.");
        }
        const data = Buffer.allocUnsafe(stat.size + 1);
        let count = 0;
        while (count < data.length) {
            const { bytesRead } = await fd.read(data, count, data.length - count);
            if (!bytesRead) break;
            count += bytesRead;
        }
        if (count !== stat.size) throw new Error("Файл изменился при чтении.");
        return data.subarray(0, count);
    } finally { await fd.close(); }
}

function inside(root, file) {
    const relative = path.relative(root, file);
    return relative !== "" && relative !== ".." && !relative.startsWith(".." + path.sep) && !path.isAbsolute(relative);
}

async function resolveLocal(root, name) {
    if (!root || typeof name !== "string" || !name || /[:\0]/.test(name) || /^[\\/]/.test(name)) {
        throw new Error("Допустимы только относительные пути внутри папки документа.");
    }
    const candidate = path.resolve(root, name.replaceAll("\\", "/"));
    if (!inside(root, candidate)) throw new Error("Путь выходит за пределы папки документа.");
    const real = await fs.realpath(candidate);
    if (!inside(root, real)) throw new Error("Путь выходит за пределы папки документа.");
    return real;
}

const formats = new Map([
    ["utf8", ["utf-8",Buffer.alloc(0)]], ["utf8bom", ["utf-8",Buffer.from([239,187,191])]],
    ["utf16le", ["utf-16le",Buffer.from([255,254])]], ["utf16be", ["utf-16be",Buffer.from([254,255])]],
    ["windows1251", ["windows-1251",Buffer.alloc(0)]]
]);
const binaryCharacters = /[\0-\x08\x0E-\x1A\x1C-\x1F]/;

function decode(bytes, requested) {
    const marked = ["utf8bom","utf16le","utf16be"].find(format => {
        const bom = formats.get(format)[1];
        return bytes.subarray(0,bom.length).equals(bom);
    });
    if (marked && requested && requested !== marked) throw new Error("Метка BOM не совпадает с выбранной кодировкой.");
    const encoding = marked || requested || "utf8";
    const [label,bom] = formats.get(encoding);
    let text;
    try { text = new TextDecoder(label,{fatal:true,ignoreBOM:true}).decode(bytes.subarray(bom.length)); }
    catch { throw new Error("Файл не является текстом в выбранной кодировке."); }
    if (binaryCharacters.test(text)) throw new Error("Файл содержит двоичные данные.");
    const endings = new Set(text.match(/\r\n|\n|\r/g) || []);
    return {text:text.replace(/\r\n|\r/g,"\n"),encoding,eol:endings.size>1 ? null : [...endings][0] || "\n"};
}

let cp1251;
function encode(text, format, eol) {
    const [,bom] = formats.get(format);
    if (!text.isWellFormed() || binaryCharacters.test(text)) throw new Error("Недопустимый текст.");
    text = text.replaceAll("\n",eol);
    let body;
    if (format === "windows1251") {
        cp1251 ??= new Map(Array.from({length:256},(_,byte) => {
            try { return [new TextDecoder("windows-1251",{fatal:true}).decode(Uint8Array.of(byte)),byte]; }
            catch { return [null,byte]; }
        }));
        body = Buffer.alloc(text.length);
        let index = 0;
        for (const char of text) {
            const byte = cp1251.get(char);
            if (byte === undefined) throw new Error("В Windows-1251 нельзя записать часть символов. Сохраните копию в UTF-8.");
            body[index++] = byte;
        }
    } else if (format === "utf16le" || format === "utf16be") {
        body = Buffer.from(text,"utf16le");
        if (format === "utf16be") body.swap16();
    } else body = Buffer.from(text,"utf8");
    return Buffer.concat([bom,body]);
}

async function replaceFile(file, data, expected, limit = textLimit) {
    const tmp = path.join(path.dirname(file), ".prism-" + randomUUID());
    try {
        await fs.writeFile(tmp, data, {flag: "wx"});
        if (expected && !(await readFile(file, limit)).equals(expected)) {
            throw new Error("Файл изменился на диске. Сохраните правки в новый файл.");
        }
        if (expected) await fs.rename(tmp, file);
        else await fs.copyFile(tmp, file, require("node:fs").constants.COPYFILE_EXCL);
    } finally { await fs.rm(tmp, {force: true}).catch(() => {}); }
}

async function expandIncludes(source, root) {
    let remaining = diagramLimit;
    const active = new Set();
    const seen = new Set();
    async function expand(text, directory) {
        remaining -= Buffer.byteLength(text);
        if (remaining < 0 || active.size > 16) throw new Error("Слишком много включений PlantUML.");
        const output = [];
        for (const line of text.split(/\r\n|\r|\n/)) {
            const directive = /^\s*!(includeurl|import|include_many|include_once|include)\b(.*)$/i.exec(line);
            if (!directive) { output.push(line); continue; }
            const kind = directive[1].toLowerCase();
            const name = directive[2].trim().replace(/^"([^"]+)"$/, "$1");
            if (!root || kind === "includeurl" || kind === "import" || !name || /^[\\/]|[:\0]/.test(name)) {
                throw new Error("Допустимы только локальные включения PlantUML из папки документа.");
            }
            const file = await resolveLocal(root, path.join(directory, name.replaceAll("\\", "/")));
            if (active.has(file)) throw new Error("Циклическое включение PlantUML.");
            if (seen.has(file) && kind !== "include_many") continue;
            active.add(file);
            seen.add(file);
            try {
                const bytes = await readFile(file, remaining);
                output.push(await expand(new TextDecoder("utf-8", {fatal: true}).decode(bytes), path.relative(root, path.dirname(file))));
            } finally { active.delete(file); }
        }
        return output.join("\n");
    }
    return expand(source, "");
}

async function diagram(source, root, java, jar) {
    if (typeof source !== "string" || Buffer.byteLength(source) > diagramLimit) throw new Error("Слишком большая схема.");
    const expanded = await expandIncludes(source, root);
    const input = /@start/.test(expanded) ? expanded : "@startuml\n" + expanded + "\n@enduml\n";
    const dir = await fs.mkdtemp(path.join(os.tmpdir(), "prism-uml-"));
    try {
        return await new Promise((resolve, reject) => {
            const args = ["-Djava.awt.headless=true", "-Djava.io.tmpdir=" + dir, "-DPLANTUML_SECURITY_PROFILE=SANDBOX",
                "-jar", jar, "-charset", "UTF-8", "-tsvg", "-pipe", "-failfast2", "-Playout=smetana"];
            const env = {TEMP: dir, TMP: dir, ...(process.env.SystemRoot ? {SystemRoot: process.env.SystemRoot} : {})};
            const worker = spawn(java, args, {cwd: dir, env, windowsHide: true});
            const parts = [];
            let size = 0;
            let failure;
            const timer = setTimeout(() => { failure = "PlantUML не ответил вовремя."; worker.kill(); }, 15000);
            worker.stdout.on("data", data => {
                size += data.length;
                if (size <= textLimit) parts.push(data);
                else { failure = "Схема превышает 4 МБ."; worker.kill(); }
            });
            worker.stderr.resume();
            worker.stdin.on("error", () => {});
            worker.on("error", () => { failure = "Не удалось запустить встроенный PlantUML."; });
            worker.on("close", code => {
                clearTimeout(timer);
                const svg = Buffer.concat(parts);
                if (failure || code !== 0 || !svg.subarray(0, 512).toString().includes("<svg")) {
                    reject(new Error(failure || "Проверьте синтаксис PlantUML и локальные включения."));
                } else resolve(svg.toString("base64"));
            });
            worker.stdin.end(input, "utf8");
        });
    } finally { await fs.rm(dir, {recursive: true, force: true}); }
}

module.exports = {readFile, resolveLocal, decode, encode, formats, replaceFile, diagram, textLimit};
