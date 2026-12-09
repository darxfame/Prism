"use strict";

const frame = document.querySelector("iframe");
const editor = document.querySelector("textarea");
const shell = document.querySelector("main");
const outline = document.querySelector("#outline");
const status = document.querySelector("#status");
const filename = document.querySelector("#filename");
const openButton = document.querySelector("#open");
const saveButton = document.querySelector("#save");
const previewOrigin = "prism://preview";
let savedText = "", name = "Без названия", revision = 0, ready = false, operation = false, timer;
const reading = createReadingLayout(frame, settings => {
    if (ready) toPreview({kind:"layout",settings});
});

function toPreview(message) { frame.contentWindow.postMessage(message, previewOrigin); }
function caret() {
    const before = editor.value.slice(0,editor.selectionStart).split("\n");
    const line = before.length - 1;
    const column = before.at(-1).length;
    const height = parseFloat(getComputedStyle(editor).lineHeight);
    const y = Math.max(20, Math.min(editor.clientHeight - 15, 16 + (line + 0.5) * height - editor.scrollTop));
    return {line,column,y,end:false};
}
function render(rebuildOutline = false) {
    if (!ready) return;
    toPreview({kind:"render",text:editor.value,revision,
        anchor:shell.dataset.view === "split" ? caret() : null, outline:rebuildOutline});
}
function sync() { clearTimeout(timer); timer = setTimeout(() => render(false), 80); }
function changed() {
    const dirty = savedText !== editor.value;
    window.prism.dirty(dirty);
    filename.textContent = name + (dirty ? " •" : "");
    document.title = "Prism · " + filename.textContent;
}
function accept(state, keep = false) {
    name = state.name;
    revision = state.revision;
    savedText = state.text;
    if (!keep) editor.value = savedText;
    changed();
    render(true);
}
async function fileAction(action, success) {
    if (operation) return;
    operation = true;
    openButton.disabled = saveButton.disabled = true;
    try {
        const result = await action();
        if (result?.error) { status.textContent = result.error; return; }
        if (result) success(result);
    } catch (error) { status.textContent = error.message; }
    finally { operation = false; openButton.disabled = saveButton.disabled = false; }
}
const open = () => fileAction(() => window.prism.open(), result => { accept(result); status.textContent = ""; });
const save = as => {
    const contents = editor.value;
    return fileAction(() => window.prism.save(contents, as), result => {
        accept(result, editor.value !== contents);
        status.textContent = "Сохранено";
    });
};
function sourceLine(line, column) {
    if (!Number.isInteger(line) || line < 0 || !Number.isInteger(column) || column < 0) return;
    const lines = editor.value.split("\n");
    if (line >= lines.length) return;
    let start = 0;
    for (let i=0;i<line;i++) start += lines[i].length+1;
    const position = start + Math.min(column,lines[line].length);
    editor.focus();
    editor.setSelectionRange(position,position);
    editor.scrollTop = Math.max(0, line*parseFloat(getComputedStyle(editor).lineHeight)-editor.clientHeight/3);
}
window.addEventListener("message", async event => {
    if (event.source !== frame.contentWindow || event.origin !== previewOrigin || !event.data) return;
    const msg = event.data;
    if (msg.kind === "ready") { ready = true; reading.refresh(); render(true); return; }
    if (msg.kind === "zoomWheel" && (msg.delta === -1 || msg.delta === 1)) { reading.wheel(msg.delta); return; }
    if (msg.revision !== revision) return;
    if (msg.kind === "outline" && Array.isArray(msg.items)) {
        outline.replaceChildren(new Option("Оглавление",""));
        for (const item of msg.items) {
            if (typeof item.title === "string" && Number.isInteger(item.line) && item.line >= 0) {
                outline.add(new Option(" ".repeat(Math.max(0,Math.min(5,item.depth-1))*2)+item.title, String(item.line)));
            }
        }
        outline.disabled = outline.options.length < 2;
    } else if (msg.kind === "sourceLine") {
        sourceLine(msg.value?.line,msg.value?.column);
    } else if (msg.kind === "toggleTask" && Number.isInteger(msg.value) && msg.value >= 0) {
        const lines = editor.value.split("\n");
        if (msg.value >= lines.length) return;
        const line = lines[msg.value];
        const changedLine = line.replace(/^(\s*(?:>\s*)*(?:[-+*]|\d+[.)])\s+\[)([ xX])(\])/,(_m,a,b,c)=>a+(b===" "?"x":" ")+c);
        if (line === changedLine) return;
        let start = 0;
        for (let i=0;i<msg.value;i++) start += lines[i].length+1;
        editor.setRangeText(changedLine,start,start+line.length,"preserve");
        changed(); render(false);
    } else if (msg.kind === "plantuml" && typeof msg.source === "string" && Number.isInteger(msg.id)) {
        const result = await window.prism.plantuml(msg.source,msg.revision);
        toPreview({kind:"diagramResult",id:msg.id,result});
    }
});
openButton.addEventListener("click",open);
saveButton.addEventListener("click",()=>save(false));
window.prism.onCommand(command => {
    if (command === "open") open();
    else if (command === "save" || command === "saveAs") save(command === "saveAs");
    else reading.command(command);
});
for (const button of document.querySelectorAll("button[data-view]")) {
    button.addEventListener("click", () => {
        shell.dataset.view = button.dataset.view;
        for (const peer of document.querySelectorAll("button[data-view]")) peer.setAttribute("aria-pressed",peer===button?"true":"false");
        reading.refresh();
        render(false);
    });
}
editor.addEventListener("input", () => {
    changed(); clearTimeout(timer); timer = setTimeout(()=>render(true),130);
});
for (const event of ["click","keyup","scroll"]) editor.addEventListener(event,sync);
outline.addEventListener("change", () => {
    if (outline.value === "") return;
    const line = Number(outline.value);
    if (shell.dataset.view !== "reading") sourceLine(line,0);
    if (shell.dataset.view !== "source") toPreview({kind:"jump",line});
    outline.selectedIndex = 0;
});
window.prism.initial().then(state => {accept(state); if (state.error) status.textContent=state.error;});
