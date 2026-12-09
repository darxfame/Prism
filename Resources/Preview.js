"use strict";

const markdownRenderer = window.markdownit({
    // Render raw HTML as text. Keep markdown-it's URL validation for links.
    html: false,
    linkify: true,
    highlight(code, language) {
        return language && window.hljs?.getLanguage(language)
            ? window.hljs.highlight(code, {language, ignoreIllegals: true}).value
            : "";
    }
}).use(window.markdownitFootnote);
const content = document.querySelector("#document");
const headingSpace = document.querySelector("#leading");
const endingSpace = document.querySelector("#trailing");
const marker = document.querySelector("#cursor");
let lastText;
let lastMode;
let currentAnchor;
let sourceLines = [];

function localURL(url) {
    if (!url || /^(?:[a-z][a-z\d+.-]*:|\/|#)/i.test(url)) return null;
    const path = url.split(/[?#]/, 1)[0];
    try {
        return "rw-image://document/?path=" + encodeURIComponent(decodeURIComponent(path));
    } catch {
        return null;
    }
}

markdownRenderer.inline.ruler.before("escape", "math_inline", (state, silent) => {
    const start = state.pos;
    const parens = state.src.startsWith("\\(", start);
    if (!parens && (state.src[start] !== "$" || /\s/.test(state.src[start + 1] || " "))) return false;
    const open = parens ? 2 : 1;
    const close = parens ? "\\)" : "$";
    let end = state.src.indexOf(close, start + open);
    while (!parens && end > start && state.src[end - 1] === "\\") {
        end = state.src.indexOf(close, end + 1);
    }
    const value = state.src.slice(start + open, end);
    if (end < 0 || !value || value.includes("\n")
        || (!parens && (/\s$/.test(value) || /\d/.test(state.src[end + 1] || "")))) return false;
    if (!silent) state.push("math_inline", "span", 0).content = value;
    state.pos = end + close.length;
    return true;
});

markdownRenderer.block.ruler.before("fence", "math_block", (state, start, end, silent) => {
    const row = index => state.src.slice(state.bMarks[index] + state.tShift[index], state.eMarks[index]);
    const first = row(start);
    if (!first.startsWith("$$") && !first.startsWith("\\[")) return false;
    const close = first.startsWith("$$") ? "$$" : "\\]";
    let value = first.slice(2);
    let next = start;
    while (!value.trimEnd().endsWith(close)) {
        next += 1;
        if (next >= end) return false;
        value += "\n" + row(next);
    }
    if (silent) return true;
    const token = state.push("math_block", "div", 0);
    token.content = value.trimEnd().slice(0, -2).trim();
    token.map = [start, next + 1];
    state.line = next + 1;
    return true;
}, {alt: ["paragraph", "reference", "blockquote"]});

function renderMath(tokens, index, displayMode) {
    const token = tokens[index];
    const attributes = markdownRenderer.renderer.renderAttrs(token);
    const output = window.katex.renderToString(token.content, {displayMode, throwOnError: false, trust: false});
    return displayMode ? "<div" + attributes + ">" + output + "</div>\n" : output;
}
markdownRenderer.renderer.rules.math_inline = (tokens, index) => renderMath(tokens, index, false);
markdownRenderer.renderer.rules.math_block = (tokens, index) => renderMath(tokens, index, true);

const standardFence = markdownRenderer.renderer.rules.fence;
markdownRenderer.renderer.rules.fence = (tokens, index, options, environment, renderer) => {
    const token = tokens[index];
    const language = token.info.trim().split(/\s+/)[0].toLowerCase();
    if (["mermaid", "plantuml", "puml"].includes(language)) {
        return '<figure class="diagram" data-diagram="' + language + '"' + renderer.renderAttrs(token)
            + '><pre><code>' + markdownRenderer.utils.escapeHtml(token.content) + '</code></pre></figure>\n';
    }
    if (token.map) {
        token.attrSet("data-first-line", token.map[0]);
        token.attrSet("data-last-line", token.map[1]);
    }
    return standardFence(tokens, index, options, environment, renderer);
};

let diagramID = 0;
let previewDark = null;
let diagramQueue = Promise.resolve();
async function renderDiagrams() {
    const diagrams = [...content.querySelectorAll("[data-diagram]")];
    const dark = previewDark ?? window.matchMedia("(prefers-color-scheme: dark)").matches;
    for (const diagram of diagrams) {
        if (!diagram.isConnected || diagram.dataset.rendered) continue;
        diagram.dataset.rendered = "true";
        const code = diagram.querySelector("code").textContent;
        const engine = diagram.dataset.diagram;
        try {
            let url;
            if (engine === "mermaid") {
                window.mermaid.initialize({startOnLoad: false, securityLevel: "strict", theme: dark ? "dark" : "neutral",
                    flowchart: {htmlLabels: false}, suppressErrorRendering: true});
                const result = await window.mermaid.render("rw-diagram-" + (++diagramID), code);
                url = "data:image/svg+xml;charset=utf-8," + encodeURIComponent(result.svg);
            } else {
                const result = await window.webkit.messageHandlers.plantuml.postMessage(code);
                if (result.error) throw new Error(result.error);
                url = "data:image/svg+xml;base64," + result.svg;
            }
            if (!diagram.isConnected) continue;
            const image = new Image();
            image.alt = engine === "mermaid" ? "Схема Mermaid" : "Схема PlantUML";
            image.src = url;
            diagram.replaceChildren(image);
        } catch (error) {
            if (!diagram.isConnected) continue;
            const message = document.createElement("div");
            message.className = "diagram-error";
            message.textContent = "Не удалось построить схему: " + error.message;
            diagram.prepend(message);
        }
    }
}

function headingsIn(source) {
    const tokens = markdownRenderer.parse(source, {});
    return tokens.flatMap((heading, index) => {
        if (heading.type !== "heading_open") return [];
        const title = tokens[index + 1].children.map(child => child.content).join("");
        return [{title, line: heading.map[0], depth: Number(heading.tag[1])}];
    });
}
function jumpToLine(line) {
    mappedElement(line)?.scrollIntoView({block: "start"});
}

markdownRenderer.core.ruler.push("preview_metadata", state => {
    const ids = new Map();
    state.tokens.forEach((token, index) => {
        if (token.map && token.tag) {
            token.attrSet("data-first-line", token.map[0]);
            token.attrSet("data-last-line", token.map[1]);
        }
        if (token.type === "heading_open") {
            const title = state.tokens[index + 1].content;
            const base = title.toLowerCase().replace(/[^\p{L}\p{N}\s_-]/gu, "").trim().replace(/\s+/g, "-") || "section";
            const count = ids.get(base) || 0;
            ids.set(base, count + 1);
            token.attrSet("id", count ? base + "-" + count : base);
        }
        if (token.type === "inline" && /^\[[ xX]\]\s/.test(token.content)) {
            const item = state.tokens[token.level >= 2 && state.tokens[index - 2]?.type === "list_item_open" ? index - 2 : -1];
            const first = token.children?.[0];
            if (item && first?.type === "text") {
                item.attrJoin("class", "task-list-item");
                const input = new state.Token("html_inline", "", 0);
                input.content = '<input type="checkbox" aria-label="Задача" data-task-line="'
                    + item.map[0] + '"' + (token.content[1] !== " " ? " checked" : "") + ">";
                first.content = first.content.slice(4);
                token.children.unshift(input);
            }
        }
        for (const child of token.children || []) {
            const attribute = child.type === "image" ? "src" : child.type === "link_open" ? "href" : null;
            if (!attribute) continue;
            const local = localURL(child.attrGet(attribute));
            if (local) child.attrSet(attribute, local);
        }
    });
});

const resizedTables = new Map();

function installTableResizers() {
    const occurrences = new Map();
    for (const table of content.querySelectorAll("table")) {
        const headers = Array.from(table.tHead?.rows[0]?.cells || []);
        if (!headers.length) continue;
        const title = JSON.stringify(headers.map(cell => cell.textContent));
        const occurrence = occurrences.get(title) || 0;
        occurrences.set(title, occurrence + 1);
        const key = title + occurrence;
        const wrapper = document.createElement("div");
        wrapper.className = "table-scroll";
        table.before(wrapper);
        wrapper.append(table);
        const group = document.createElement("colgroup");
        const columns = headers.map(() => group.appendChild(document.createElement("col")));
        table.prepend(group);

        const measure = () => headers.map(cell => cell.getBoundingClientRect().width);
        const setWidths = widths => {
            table.style.tableLayout = "fixed";
            table.style.width = widths.reduce((total, width) => total + width, 0) + "px";
            columns.forEach((column, index) => column.style.width = widths[index] + "px");
        };
        const savedWidths = resizedTables.get(key);
        if (savedWidths) setWidths(savedWidths);

        headers.forEach((cell, index) => {
            const handle = document.createElement("button");
            handle.className = "column-resize";
            handle.setAttribute("aria-label", "Ширина столбца " + cell.textContent);
            handle.title = "Перетащите для изменения ширины";
            cell.append(handle);
            let drag;
            const resize = (widths, delta) => {
                const newWidths = widths.slice();
                const style = getComputedStyle(cell);
                const minimum = parseFloat(style.minWidth) + parseFloat(style.paddingLeft) + parseFloat(style.paddingRight);
                newWidths[index] = Math.max(minimum, widths[index] + delta);
                setWidths(newWidths);
                resizedTables.set(key, newWidths);
            };
            handle.addEventListener("pointerdown", event => {
                if (event.button !== 0) return;
                event.preventDefault();
                handle.setPointerCapture(event.pointerId);
                drag = { start: event.clientX + wrapper.scrollLeft, widths: measure() };
                handle.dataset.dragging = "";
            });
            handle.addEventListener("pointermove", event => {
                if (drag) resize(drag.widths, event.clientX + wrapper.scrollLeft - drag.start);
            });
            handle.addEventListener("lostpointercapture", () => {
                drag = null;
                delete handle.dataset.dragging;
                if (currentAnchor) alignPreview(currentAnchor);
            });
            handle.addEventListener("keydown", event => {
                if (event.key !== "ArrowLeft" && event.key !== "ArrowRight") return;
                event.preventDefault();
                resize(measure(), event.key === "ArrowRight" ? 12 : -12);
                if (currentAnchor) alignPreview(currentAnchor);
            });
        });
    }
}

function updatePreview(text, markdown, anchor) {
    if (text !== lastText || markdown !== lastMode) {
        const previousScroll = window.scrollY;
        sourceLines = text.split(/\r\n|\n|\r/);
        if (markdown) {
            content.innerHTML = markdownRenderer.render(text);
            installTableResizers();
            diagramQueue = diagramQueue.then(renderDiagrams);
        } else {
            const pre = document.createElement("pre");
            pre.textContent = text;
            content.replaceChildren(pre);
        }
        lastText = text;
        lastMode = markdown;
        window.scrollTo(0, previousScroll);
    }
    if (anchor) {
        alignPreview(anchor);
    } else {
        currentAnchor = null;
        marker.hidden = true;
        const previousScroll = window.scrollY - headingSpace.offsetHeight;
        headingSpace.style.height = "";
        endingSpace.style.height = "";
        window.scrollTo(0, previousScroll);
    }
}

function mappedElement(line) {
    let match;
    let bestDistance = Infinity;
    let bestSpan = Infinity;
    for (const element of content.querySelectorAll("[data-first-line]")) {
        const first = Number(element.dataset.firstLine);
        const last = Number(element.dataset.lastLine);
        const distance = Math.max(first - line, line - last + 1, 0);
        const span = last - first;
        if (distance < bestDistance || (distance === bestDistance && span <= bestSpan)) {
            match = element;
            bestDistance = distance;
            bestSpan = span;
        }
    }
    return match;
}

function caretGeometry(element, anchor) {
    const first = Number(element.dataset.firstLine);
    const last = Number(element.dataset.lastLine);
    const fallback = block => ({rect: block.getBoundingClientRect(), block: true, end: false});
    if (element.matches(".diagram, .katex-display, div:has(> .katex-display)")) return fallback(element);

    const walker = document.createTreeWalker(element, NodeFilter.SHOW_TEXT, node => {
        return node.parentElement.closest(".katex, [aria-hidden=true]") ? NodeFilter.FILTER_REJECT : NodeFilter.FILTER_ACCEPT;
    });
    const textNodes = [];
    while (walker.nextNode()) textNodes.push(walker.currentNode);
    const text = textNodes.map(node => node.data).join("");
    if (!text.length) return fallback(element);

    let offset;
    let trailing = false;
    if (element.tagName === "CODE" && element.parentElement.tagName === "PRE") {
        const rows = text.split("\n");
        const row = Math.max(0, Math.min(rows.length - 1, anchor.line - first - 1));
        offset = rows.slice(0, row).reduce((sum, item) => sum + item.length + 1, 0)
            + Math.min(anchor.column, rows[row].length);
    } else {
        const rawLine = sourceLines[anchor.line] || "";
        const math = [...rawLine.matchAll(/\\\([^\n]+?\\\)|(?<!\\)\$(?!\$)[^\n$]+?(?<!\\)\$/g)];
        const formula = math.findIndex(match => match.index <= anchor.column && anchor.column < match.index + match[0].length);
        const renderedMath = element.querySelectorAll(".katex");
        if (formula >= 0 && renderedMath[formula]) return fallback(renderedMath[formula]);
        ({offset, trailing} = matchedTextOffset(text, first, last, anchor, element.querySelector("a") !== null));
    }
    const atEnd = offset >= text.length || trailing;
    if (trailing) offset = Math.max(0, offset - 1);
    offset = Math.min(offset, text.length - 1);
    for (const node of textNodes) {
        if (offset >= node.length) {
            offset -= node.length;
            continue;
        }
        // A selected UTF-16 code unit can be part of a surrogate pair.
        if (/[\uDC00-\uDFFF]/.test(node.data[offset]) && offset > 0) offset -= 1;
        if (/[\r\n]/.test(node.data[offset]) && offset > 0) offset -= 1;
        const range = document.createRange();
        range.setStart(node, offset);
        const length = node.data.codePointAt(offset) > 0xFFFF ? 2 : 1;
        range.setEnd(node, Math.min(node.length, offset + length));
        const rect = range.getBoundingClientRect();
        if (rect.height > 0) return {rect, block: false, end: atEnd};
        break;
    }
    return fallback(element);
}

function linkEnd(source, closeLabel) {
    const {parseLinkDestination, parseLinkTitle} = markdownRenderer.helpers;
    const rest = source.slice(closeLabel + 2);
    let position = rest.search(/\S/);
    if (position < 0) return -1;
    const destination = parseLinkDestination(rest, position, rest.length);
    if (destination.ok) {
        if (!markdownRenderer.validateLink(markdownRenderer.normalizeLink(destination.str))) return -1;
        position = destination.pos;
        const whitespace = rest.slice(position).match(/^\s+/);
        if (whitespace) {
            position += whitespace[0].length;
            const title = parseLinkTitle(rest, position, rest.length);
            if (title.ok) position = title.pos + rest.slice(title.pos).match(/^\s*/)[0].length;
        }
    }
    return rest[position] === ")" ? closeLabel + 2 + position : -1;
}

function matchedTextOffset(rendered, first, last, anchor, hasLinks) {
    const characters = [];
    let target = -1;
    let trailing = false;
    for (let line = first; line < last; line++) {
        const source = sourceLines[line] || "";
        const prefix = source.match(/^\s*(?:>\s*)*(?:#{1,6}\s+|[-*+]\s+(?:\[[ xX]\]\s+)?|\d+[.)]\s+(?:\[[ xX]\]\s+)?|)/)[0].length;
        const state = hasLinks && source.includes("](")
            ? new markdownRenderer.inline.State(source, markdownRenderer, {}, []) : null;
        let closeLabel = -1;
        let endLink = -1;
        let literalEnd = -1;
        for (let index = prefix; index < source.length; index++) {
            if (index === closeLabel) {
                if (line === anchor.line && anchor.column >= index && anchor.column <= endLink) {
                    target = characters.length;
                    trailing = true;
                }
                index = endLink;
                continue;
            }
            if (line === anchor.line && target < 0 && index >= anchor.column) target = characters.length;
            if (state && index >= literalEnd && (source[index] === "`" || source[index] === "\\")) {
                state.pos = index;
                markdownRenderer.inline.skipToken(state);
                literalEnd = state.pos;
            }
            if (state && index >= literalEnd && index > endLink && source[index] === "[" && source[index - 1] !== "!") {
                const label = markdownRenderer.helpers.parseLinkLabel(state, index, true);
                if (label >= 0 && source[label + 1] === "(") {
                    endLink = linkEnd(source, label);
                    if (endLink >= 0) {
                        closeLabel = label;
                        continue;
                    }
                }
            }
            characters.push(source[index]);
        }
        if (line === anchor.line && target < 0) target = characters.length;
        characters.push(" ");
    }
    if (target < 0) target = anchor.line < first ? 0 : characters.length;
    // ponytail: Match nearby visible glyphs. A complete source map would cover syntax spanning several lines.
    let at = 0;
    for (let index = 0; index < rendered.length; index++) {
        const glyph = /\s/.test(rendered[index]) ? " " : rendered[index];
        const max = Math.min(at + 96, characters.length);
        let match = at;
        while (match < max && characters[match] !== glyph) match++;
        if (match >= max) continue;
        if (match >= target) return {offset: index, trailing};
        at = match + 1;
    }
    return {offset: rendered.length, trailing};
}

function alignPreview(anchor) {
    currentAnchor = anchor;
    const block = mappedElement(anchor.line);
    if (!block) {
        marker.hidden = true;
        return;
    }
    const caret = caretGeometry(block, anchor);
    const row = caret.rect;
    const rowWithoutLeadingSpace = row.top + row.height / 2 + window.scrollY - headingSpace.offsetHeight;
    const targetY = Math.max(4, Math.min(window.innerHeight - 4, anchor.y));
    const leading = Math.max(0, Math.ceil(targetY - rowWithoutLeadingSpace));
    headingSpace.style.height = leading + "px";
    endingSpace.style.height = "0px";
    const rowPosition = rowWithoutLeadingSpace + leading;
    const scrollTarget = rowPosition - targetY;
    const naturalBottom = endingSpace.getBoundingClientRect().top + window.scrollY;
    const extra = Math.max(0, Math.ceil(scrollTarget + window.innerHeight - naturalBottom));
    endingSpace.style.height = extra + "px";
    marker.style.top = rowPosition + "px";
    marker.style.left = (caret.end ? row.right : row.left) + window.scrollX + "px";
    marker.style.height = (caret.block ? Math.min(24, row.height) : row.height) + "px";
    marker.toggleAttribute("data-block", caret.block);
    marker.hidden = false;
    window.scrollTo(0, scrollTarget);
}

content.addEventListener("change", event => {
    const task = event.target.closest("input[data-task-line]");
    if (task) window.webkit.messageHandlers.toggleTask.postMessage(Number(task.dataset.taskLine));
});

content.addEventListener("click", event => {
    if (event.target.closest("input, .column-resize")) return;
    const selection = window.getSelection();
    if (!currentAnchor || event.target.closest("a") || (selection && !selection.isCollapsed)) return;
    const block = event.target.closest("[data-first-line]");
    if (!block) return;
    const first = Number(block.dataset.firstLine);
    const last = Number(block.dataset.lastLine);
    const caret = document.caretRangeFromPoint(event.clientX, event.clientY);
    let line = first;
    let column = 0;
    if (caret && block.contains(caret.startContainer) && !block.matches(".diagram, .katex-display")) {
        const range = document.createRange();
        range.selectNodeContents(block);
        range.setEnd(caret.startContainer, caret.startOffset);
        const offset = range.toString().length;
        if (block.tagName === "CODE" && block.parentElement.tagName === "PRE") {
            const prefix = block.textContent.slice(0, offset).split("\n");
            line = Math.min(last - 1, first + prefix.length);
            column = prefix.at(-1).length;
        } else {
            const rendered = block.textContent;
            let seen = 0;
            for (let index = first; index < last; index++) {
                const source = sourceLines[index] || "";
                const label = source.trim().replace(/^(?:#{1,6}\s+|>\s*|[-*+]\s+|\d+\.\s+)/, "");
                const position = label ? rendered.indexOf(label, seen) : -1;
                if (position < 0 || position > offset) continue;
                seen = position + label.length;
                line = index;
                column = Math.max(0, source.indexOf(label)) + Math.min(label.length, offset - position);
            }
        }
    }
    window.webkit.messageHandlers.sourceLine.postMessage({line, column, y: event.clientY});
});

content.addEventListener("load", () => {
    if (currentAnchor) alignPreview(currentAnchor);
}, true);
window.addEventListener("resize", () => {
    if (currentAnchor) alignPreview(currentAnchor);
});

function refreshDiagramAppearance() {
    if (!lastMode) return;
    const text = lastText;
    lastText = undefined;
    updatePreview(text, true, currentAnchor);
}

function setPreviewTheme(colors, dark) {
    const root = document.documentElement;
    for (const [name, value] of Object.entries(colors)) root.style.setProperty(name, value);
    root.style.colorScheme = dark ? "dark" : "light";
    const previous = previewDark;
    previewDark = dark;
    if (previous !== null && previous !== dark) refreshDiagramAppearance();
    else if (currentAnchor) alignPreview(currentAnchor);
}

window.matchMedia("(prefers-color-scheme: dark)").addEventListener("change", () => {
    if (previewDark === null) refreshDiagramAppearance();
});
