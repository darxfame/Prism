"use strict";

const frame = document.querySelector("iframe");
const template = document.querySelector("textarea");
const docs = new Map(), tabbar = document.querySelector("#tabs");
let editor = template, active;
const shell = document.querySelector("main");
const outline = document.querySelector("#outline");
const status = document.querySelector("#status");
const filename = document.querySelector("#filename");
const openButton = document.querySelector("#open");
const saveButton = document.querySelector("#save");
const previewOrigin = "prism://preview";
const mdModes = [...document.querySelectorAll("button[data-view]")].filter(button => button.dataset.view !== "source");
let markdown = true, revision = 0, ready = false, operation = false, timer;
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
    if (!ready || !active || !markdown) return;
    toPreview({kind:"render",text:editor.value,revision,documentId:active.id,
        anchor:shell.dataset.view === "split" ? caret() : null, outline:rebuildOutline});
}
function sync() { clearTimeout(timer); timer = setTimeout(() => render(false), 80); }
function changed() {
    if (!active) return;
    const dirty = active.savedText !== editor.value;
    window.prism.dirty(active.id,dirty);
    active.dirty = dirty;
    active.label.textContent = dirty ? active.name+" •" : active.name;
    filename.textContent = active.label.textContent;
    document.title = "Prism · "+filename.textContent;
}
function makeDocument(item,text) {
    const input = docs.size === 0 && !template.dataset.document ? template : template.cloneNode(false);
    input.removeAttribute("id");
    input.dataset.document = item.id;
    input.value = text ?? "";
    input.hidden = true;
    if (!input.parentNode) document.querySelector("#source-body").append(input);
    input.addEventListener("input",() => {
        changed(); clearTimeout(timer); timer = setTimeout(()=>render(true),130);
    });
    for (const event of ["click","keyup","scroll"]) input.addEventListener(event,() => {if (editor === input) sync();});
    const tab = document.createElement("div"), label = document.createElement("button"), close = document.createElement("button");
    tab.className = "tab";
    label.title = item.name;
    label.addEventListener("click",() => fileAction(() => window.prism.activate(item.id),accept));
    close.textContent = "×";
    close.setAttribute("aria-label","Закрыть "+item.name);
    close.addEventListener("click",() => closeTab(item.id));
    tab.append(label,close);
    tabbar.append(tab);
    return {id:item.id,input,tab,label,close,name:item.name,savedText:text,view:"split"};
}
function accept(state) {
    clearTimeout(timer);
    for (const item of state.tabs) {
        if (!docs.has(item.id)) docs.set(item.id,makeDocument(item,item.id===state.id ? state.text : undefined));
    }
    for (const [id,doc] of docs) {
        if (!state.tabs.some(tab => tab.id === id)) {
            doc.input.remove(); doc.tab.remove(); docs.delete(id);
        }
    }
    const switched = active?.id !== state.id;
    active = docs.get(state.id);
    active.name = state.name;
    if (active.savedText === undefined) active.input.value = state.text;
    active.savedText = state.text;
    editor = active.input;
    for (const doc of docs.values()) {
        doc.input.hidden = doc !== active;
        doc.label.setAttribute("aria-current",String(doc === active));
    }
    for (const item of state.tabs) {
        const doc = docs.get(item.id);
        doc.name = item.name;
        doc.label.title = item.name;
        doc.close.setAttribute("aria-label","Закрыть "+item.name);
        doc.label.textContent = item.name+((doc.savedText === undefined ? item.dirty : doc.input.value !== doc.savedText) ? " •" : "");
    }
    revision = state.revision;
    markdown = state.markdown !== false;
    for (const button of mdModes) button.disabled = !markdown;
    outline.disabled = !markdown;
    document.querySelector("#ruler-toggle").disabled = !markdown;
    setMode(markdown ? active.view : "source");
    editing.setEditor(editor);
    if (switched) {
        if (shell.dataset.view !== "reading") editor.focus();
        else active.label.focus();
    }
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
        if (result) { status.textContent = result.warning || ""; success(result); }
    } catch (error) { status.textContent = error.message; }
    finally { operation = false; openButton.disabled = saveButton.disabled = false; }
}
const open = format => fileAction(() => window.prism.open(format),accept);
const createTab = () => fileAction(() => window.prism.create(),accept);
const closeTab = id => fileAction(() => window.prism.close(id),accept);
const save = (as,format) => {
    if (!active) return;
    const id = active.id, contents = editor.value;
    return fileAction(() => window.prism.save(id,contents,as,format),result => {
        accept(result);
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
    if (!active || msg.revision !== revision) return;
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
openButton.addEventListener("click",() => open());
document.querySelector("#new").addEventListener("click",createTab);
saveButton.addEventListener("click",()=>save(false));
window.prism.onCommand(command => {
    if (command === "open") open();
    else if (command === "open1251") open("windows1251");
    else if (command.startsWith("encoding:")) save(true,command.slice(9));
    else if (command === "new") createTab();
    else if (command === "close" && active) closeTab(active.id);
    else if (command === "save" || command === "saveAs") save(command === "saveAs");
    else if (!editing.command(command)) reading.command(command);
});
function setMode(mode) {
    shell.dataset.view = mode;
    for (const peer of document.querySelectorAll("button[data-view]")) peer.setAttribute("aria-pressed",String(peer.dataset.view===mode));
    reading.refresh();
}
const editing = createEditorTools(() => {
    if (active && shell.dataset.view === "reading") { active.view = "split"; setMode("split"); }
});
for (const button of document.querySelectorAll("button[data-view]")) {
    button.addEventListener("click", () => {
        if (markdown && active) active.view = button.dataset.view;
        setMode(button.dataset.view);
        editing.refresh();
        render(false);
    });
}
outline.addEventListener("change", () => {
    if (outline.value === "") return;
    const line = Number(outline.value);
    if (shell.dataset.view !== "reading") sourceLine(line,0);
    if (shell.dataset.view !== "source") toPreview({kind:"jump",line});
    outline.selectedIndex = 0;
});
window.prism.initial().then(state => { if (state.id) accept(state); if (state.error) status.textContent=state.error; });
