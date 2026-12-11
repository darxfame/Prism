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
        const context = window.prismPreviewContext?.();
        return "rw-image://document/?path=" + encodeURIComponent(decodeURIComponent(path))
            + (context ? "&view=" + encodeURIComponent(context.revision) : "");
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

let diagramPageScale = 1;
const diagramSizes = new WeakMap();
const diagramResize = typeof ResizeObserver === "function" ? new ResizeObserver(entries => {
    for (const {target} of entries) diagramSizes.get(target)?.();
}) : null;
function setPreviewPageScale(scale) {
    if (!Number.isFinite(scale) || scale < 0.7 || scale > 2.5) return;
    diagramPageScale = scale;
    for (const viewport of content.querySelectorAll(".diagram-view")) diagramSizes.get(viewport)?.();
}

function diagramIntrinsicWidth(svgHead) {
    const tag = svgHead.match(/<svg(?:\s|>)[^>]*>/i)?.[0] ?? "";
    const box = tag.match(/\sviewBox\s*=\s*["']([^"']+)["']/i)?.[1]?.trim().split(/[\s,]+/);
    const width = Number(box?.[2]);
    return box?.length === 4 && Number.isFinite(width) && width > 0 ? Math.min(width, 16384) : 0;
}
function installZoomView(image, intrinsicWidth, diagram = null) {
    const tools = document.createElement("span");
    tools.className = "diagram-tools";
    tools.setAttribute("role", "group");
    tools.setAttribute("aria-label", diagram ? "Масштаб схемы" : "Масштаб изображения");
    const viewport = document.createElement("span");
    viewport.className = "diagram-view";
    viewport.tabIndex = 0;
    viewport.setAttribute("role", "region");
    viewport.setAttribute("aria-label", image.alt || "Изображение");
    const percentages = [50, 75, 100, 125, 150, 200, 300, 400, 600, 800];
    const fit = percentages.indexOf(100);
    let step = fit, local = false;
    const label = document.createElement("output");
    label.setAttribute("aria-label", "Масштаб относительно вписывания");
    const button = (text, title, action) => {
        const node = document.createElement("button");
        node.type = "button";
        node.textContent = text;
        node.title = title;
        node.setAttribute("aria-label", title);
        node.addEventListener("click", action);
        return node;
    };
    const minus = button("−", diagram ? "Уменьшить схему" : "Уменьшить изображение", () => change(step - 1));
    const plus = button("+", diagram ? "Увеличить схему" : "Увеличить изображение", () => change(step + 1));
    const reset = button("Вписать", "Сбросить масштаб и вписать в колонку", () => {
        change(fit);
        viewport.scrollLeft = 0;
    });
    function change(next, manual = true) {
        local = manual;
        step = Math.min(percentages.length - 1, Math.max(0, next));
        label.textContent = percentages[step] + " %";
        size();
        minus.disabled = step === 0;
        plus.disabled = step === percentages.length - 1;
    }
    function size() {
        if (!image.naturalWidth || !viewport.clientWidth) return;
        const fitWidth = Math.min(intrinsicWidth || image.naturalWidth,viewport.clientWidth * (local ? 1 : Math.max(1,diagramPageScale)));
        image.style.width = (fitWidth * percentages[step] / 100) + "px";
    }
    image.addEventListener("load", size, {once: true});
    viewport.addEventListener("wheel", event => {
        if (!event.ctrlKey || !event.deltaY) return;
        event.preventDefault();
        event.stopPropagation();
        change(step - Math.sign(event.deltaY));
    }, {passive: false});
    tools.append(minus, label, plus, reset);
    if (diagram) {
        viewport.append(image);
        diagram.replaceChildren(tools, viewport);
    } else {
        const link = image.closest("a");
        const item = link?.childNodes.length === 1 ? link : image;
        const wrapper = document.createElement("span");
        wrapper.className = "markdown-image-zoom";
        item.before(wrapper);
        wrapper.append(tools, viewport);
        viewport.append(item);
        // Keep controls out of the parent link when the link also contains text.
        if (link && item === image) link.after(tools);
        const reserveWidth = () => wrapper.style.setProperty("--image-width", image.naturalWidth + "px");
        reserveWidth();
        image.addEventListener("load", reserveWidth, {once:true});
    }
    diagramSizes.set(viewport,size);
    diagramResize?.observe(viewport);
    change(fit, false);
}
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
            let url, svgHead;
            if (engine === "mermaid") {
                window.mermaid.initialize({startOnLoad: false, securityLevel: "strict", theme: dark ? "dark" : "neutral",
                    flowchart: {htmlLabels: false}, suppressErrorRendering: true});
                const result = await window.mermaid.render("rw-diagram-" + (++diagramID), code);
                svgHead = result.svg.slice(0,8192);
                url = "data:image/svg+xml;charset=utf-8," + encodeURIComponent(result.svg);
            } else {
                const result = await window.webkit.messageHandlers.plantuml.postMessage(code);
                if (result.error) throw new Error(result.error);
                svgHead = atob(result.svg.slice(0,8192));
                url = "data:image/svg+xml;base64," + result.svg;
            }
            if (!diagram.isConnected) continue;
            const image = new Image();
            image.alt = engine === "mermaid" ? "Схема Mermaid" : "Схема PlantUML";
            image.src = url;
            installZoomView(image, diagramIntrinsicWidth(svgHead), diagram);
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
let tableResizeObservers = [];

function tableSourceKey(table) {
    const first=Number(table.dataset.firstLine), last=Number(table.dataset.lastLine);
    if (!Number.isInteger(first) || !Number.isInteger(last) || first<0 || first>=last || last>sourceLines.length) return null;
    // Ignore absolute line numbers: unrelated edits above a table must not change its identity.
    let a=2166136261,b=0x9e3779b9;
    for (let i=first;i<last;i++) {
        const line=sourceLines[i];
        for (let j=0;j<=line.length;j++) {
            const code=j===line.length ? 10 : line.charCodeAt(j);
            a=Math.imul(a^code,16777619);
            b=Math.imul(b^code,0x85ebca6b);
        }
    }
    return (a>>>0).toString(16).padStart(8,"0")+(b>>>0).toString(16).padStart(8,"0");
}

function installTableResizers() {
    const bridge=window.prismTableDimensions?.();
    const cache=bridge?.sizes ?? resizedTables;
    function remember(key,value) {
        if (value) {
            if (!cache.has(key) && cache.size>=64) cache.delete(cache.keys().next().value);
            cache.set(key,value);
        } else cache.delete(key);
        bridge?.save(key,value);
    }
    const tables=Array.from(content.querySelectorAll("table"),table=>[table,tableSourceKey(table)]);
    const counts=new Map();
    for (const [,key] of tables) counts.set(key,(counts.get(key) ?? 0)+1);
    for (const [table,identity] of tables) {
        const headers = Array.from(table.tHead?.rows[0]?.cells || []);
        const rows = Array.from(table.rows);
        if (!headers.length) continue;
        // Exact duplicates have no safe identity across edits; do not hand one table's sizes to another.
        if (identity && counts.get(identity)>1 && cache.has(identity)) remember(identity,null);
        const key=identity && counts.get(identity)===1 ? identity : null;
        const prior=key && cache.get(key);
        const savedWidths=prior?.widths?.length===headers.length ? prior.widths : null;
        const saved={widths:savedWidths,heights:prior?.heights?.slice() ?? []};
        const persist=()=>{
            if (key) remember(key,{widths:saved.widths?.length<=128 ? saved.widths.slice() : null,heights:saved.heights.slice(0,512)});
        };
        const wrapper = document.createElement("div");
        wrapper.className = "table-scroll";
        table.before(wrapper);
        wrapper.append(table);
        const group = document.createElement("colgroup");
        const columns = headers.map(() => group.appendChild(document.createElement("col")));
        table.prepend(group);

        const widths = () => headers.map(cell => cell.getBoundingClientRect().width);
        const setWidths = values => {
            table.style.tableLayout = "fixed";
            table.style.width = values.reduce((total, width) => total + width, 0) + "px";
            columns.forEach((column, index) => column.style.width = values[index] + "px");
        };
        if (saved.widths) setWidths(saved.widths);
        rows.forEach((row, index) => {
            if (saved.heights[index]) row.style.height = saved.heights[index] + "px";
        });

        const rail = document.createElement("div");
        rail.className = "table-resize-rail";
        wrapper.append(rail);
        const makeHandle = (axis, label, measure, resize) => {
            const column = axis === "column";
            const handle = document.createElement("button");
            handle.type = "button";
            handle.className = "table-resize " + axis + "-resize";
            handle.setAttribute("aria-label", label);
            handle.title = column ? "Потяните границу столбца" : "Потяните границу строки";
            rail.append(handle);
            let drag;
            const position = event => column ? event.clientX + wrapper.scrollLeft : event.clientY + window.scrollY;
            const finish = () => {
                if (!drag) return;
                if (drag.changed) persist();
                drag = null;
                delete handle.dataset.dragging;
                if (currentAnchor) alignPreview(currentAnchor);
            };
            handle.addEventListener("pointerdown", event => {
                if (event.button !== 0 || drag) return;
                event.preventDefault();
                handle.setPointerCapture(event.pointerId);
                drag = { id: event.pointerId, start: position(event), size: measure() };
                handle.dataset.dragging = "";
            });
            handle.addEventListener("pointermove", event => {
                if (drag?.id !== event.pointerId) return;
                const delta=position(event)-drag.start;
                if (delta || drag.changed) resize(drag.size,delta);
                drag.changed ||= delta!==0;
            });
            for (const event of ["pointerup","pointercancel","lostpointercapture"]) handle.addEventListener(event,finish);
            handle.addEventListener("keydown", event => {
                const increase = column ? "ArrowRight" : "ArrowDown";
                const decrease = column ? "ArrowLeft" : "ArrowUp";
                if (event.key !== increase && event.key !== decrease) return;
                event.preventDefault();
                resize(measure(), (event.key === increase ? 1 : -1) * (event.shiftKey ? 24 : 8));
                persist();
                if (currentAnchor) alignPreview(currentAnchor);
            });
            return handle;
        };

        // One handle per boundary rather than one per cell. Pointer users can grab any
        // point along it, while keyboard users tab through the separators only once.
        const columnHandles = headers.map((cell, index) => makeHandle(
            "column", "Ширина столбца " + (cell.textContent.trim() || (index + 1)), widths,
            (startingWidths, delta) => {
                const next = startingWidths.slice();
                const style = getComputedStyle(cell);
                const minimum = parseFloat(style.minWidth) + parseFloat(style.paddingLeft) + parseFloat(style.paddingRight);
                next[index] = Math.min(16384,Math.max(minimum || 0, startingWidths[index] + delta));
                setWidths(next);
                saved.widths = next;
                updateHandles();
            }
        ));
        const rowHandles = rows.map((row, index) => makeHandle(
            "row", "Высота строки " + (index + 1), () => row.getBoundingClientRect().height,
            (height, delta) => {
                // A table row's CSS height is a minimum; wrapped content is never clipped.
                const next = Math.min(16384,Math.max(0, Math.round(height + delta)));
                row.style.height = next + "px";
                saved.heights[index] = next;
                updateHandles();
            }
        ));
        function updateHandles() {
            const bounds = table.getBoundingClientRect();
            const parent = wrapper.getBoundingClientRect();
            const left = bounds.left - parent.left + wrapper.scrollLeft;
            const top = bounds.top - parent.top + wrapper.scrollTop;
            const columnEdges = headers.map(cell =>
                Math.min(bounds.width - 4.5, cell.getBoundingClientRect().right - bounds.left));
            const rowEdges = rows.map(row =>
                Math.min(bounds.height - 4.5, row.getBoundingClientRect().bottom - bounds.top));
            rail.style.left = left + "px";
            rail.style.top = top + "px";
            rail.style.width = bounds.width + "px";
            rail.style.height = bounds.height + "px";
            // Keep the outside boundary reachable without adding scrollable overflow.
            columnHandles.forEach((handle, index) => handle.style.left = columnEdges[index] + "px");
            rowHandles.forEach((handle, index) => handle.style.top = rowEdges[index] + "px");
        }
        updateHandles();
        // Width/height shifts from the window, font or diagram/image loading must
        // not leave the hit regions detached from the displayed table borders.
        const observer = new ResizeObserver(updateHandles);
        observer.observe(table);
        headers.forEach(header => observer.observe(header));
        rows.forEach(row => observer.observe(row));
        tableResizeObservers.push(observer);
    }
}

function updatePreview(text, markdown, anchor) {
    if (text !== lastText || markdown !== lastMode) {
        const previousScroll = window.scrollY;
        tableResizeObservers.forEach(observer => observer.disconnect());
        tableResizeObservers = [];
        for (const viewport of content.querySelectorAll(".diagram-view")) diagramResize?.unobserve(viewport);
        sourceLines = text.split(/\r\n|\n|\r/);
        if (markdown) {
            content.innerHTML = markdownRenderer.render(text);
            if (window.prismPreviewContext) {
                for (const image of content.querySelectorAll('img[src^="rw-image:"], img[src^="data:"]')) {
                    const install = () => { if (image.isConnected) installZoomView(image, 0); };
                    if (image.naturalWidth) install();
                    else image.addEventListener("load", install, {once:true});
                }
            }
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
    if (event.target.closest("input, button, .diagram-view, .table-resize")) return;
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
