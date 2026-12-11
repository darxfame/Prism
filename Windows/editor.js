"use strict";

const $ = id => document.getElementById(id);
const previewOrigin = "prism://preview", workspace = $("workspace"), divider = $("workspace-divider");
const openButton = $("open"), saveButton = $("save"), saveAllButton = $("save-all"), rulerButton = $("ruler-toggle"), numbers = $("numbers");
const outline = $("outline"), status = $("status"), docs = new Map(), zoom = createWorkspaceZoom();
const modes = [...document.querySelectorAll("button[data-view]")];
const groupTemplate = $("group-template");
const editorTemplate = groupTemplate.content.querySelector("textarea");
editorTemplate.remove();
let focused = 0, operation = false, grouped = false, draggedTab = null, workspaceReplacing=false;
let showNumbers = localStorage.getItem("prism.lineNumbers") === "1";

function place(parent,node) {
    if (node.parentNode === parent) return;
    if (node.isConnected) parent.moveBefore(node,null);
    else parent.append(node);
}

function createGroup(node,index) {
    node.append(groupTemplate.content.cloneNode(true));
    const find = id => node.querySelector("[data-ui="+id+"]");
    const frame = node.querySelector("iframe"), shell = node.querySelector(".document-panes");
    const tabbar = find("tabs"), source = find("source-body"), gutter=find("gutter");
    let active, ready = false, loaded = false, timer, readings = [];
    function toPreview(message) { frame.contentWindow?.postMessage(message,previewOrigin); }
    const reading = createReadingLayout(node,frame,index,settings => {
        if (ready) toPreview({kind:"layout",settings});
    });
    function caret(input) {
        const before = input.value.slice(0,input.selectionStart).split("\n"), line = before.length-1;
        const height = parseFloat(getComputedStyle(input).lineHeight);
        const y = Math.max(20,Math.min(input.clientHeight-15,16+(line+0.5)*height-input.scrollTop));
        return {line,column:before.at(-1).length,y,end:false};
    }
    function render(rebuild = false) {
        if (!ready || !active?.markdown || node.hidden) return;
        const input = active.input;
        toPreview({kind:"render",text:input.value,revision:active.revision,documentId:active.id,
            anchor:["split","stack"].includes(shell.dataset.view) ? caret(input) : null,outline:rebuild,
            tableSizes:[...active.tableSizes]});
    }
    function sync(rebuild = false) {
        clearTimeout(timer);
        timer = setTimeout(()=>render(rebuild),rebuild ? 125 : 65);
    }
    function positionEditor() {
        if (!active) return;
        const input=active.input;
        if (input.dataset.group!==String(index)) return;
        const rect=source.getBoundingClientRect();
        input.hidden=node.hidden || rect.width===0 || rect.height===0 || shell.dataset.view==="reading";
        if (input.hidden) return;
        const gutterWidth=gutter.getBoundingClientRect().width;
        Object.assign(input.style,{left:(rect.left+gutterWidth)+"px",top:rect.top+"px",
            width:(rect.width-gutterWidth)+"px",height:rect.height+"px"});
    }
    const positioning=new ResizeObserver(positionEditor);
    positioning.observe(source); positioning.observe(gutter);
    window.addEventListener("resize",positionEditor);
    function setMode(mode) {
        shell.dataset.view = mode;
        reading.refresh();
        positionEditor();
        editing.refresh();
    }
    const editing = createEditorTools(node,() => {
        if (shell.dataset.view === "reading" && active) {
            active.view = "split"; setMode("split"); updateHeader(); render();
        }
    });
    function setDocument(doc) {
        if (active?.id !== doc?.id) { readings = []; clearTimeout(timer); }
        active = doc;
        if (doc) {
            editing.setEditor(doc.input);
            setMode(doc.markdown ? doc.view : "source");
        } else editing.setEditor(null);
        render(true);
    }
    function sourceLine(line,column) {
        if (!active || !Number.isInteger(line) || line<0 || !Number.isInteger(column) || column<0) return;
        const input = active.input, lines = input.value.split("\n");
        if (line>=lines.length) return;
        let start = 0;
        for (let i=0;i<line;i++) start += lines[i].length+1;
        const position = start+Math.min(column,lines[line].length);
        if (shell.dataset.view === "reading") return;
        input.focus();
        input.setSelectionRange(position,position);
        input.scrollTop = Math.max(0,line*parseFloat(getComputedStyle(input).lineHeight)-input.clientHeight/3);
    }
    function sendPageZoom() { if (ready) toPreview({kind:"pageScale",value:zoom.level}); }
    window.addEventListener("prism-page-zoom",sendPageZoom);
    async function receive(event) {
        if (event.source !== frame.contentWindow || event.origin !== previewOrigin || !event.data) return;
        const msg = event.data;
        if (msg.kind === "ready") { ready=true; sendPageZoom(); reading.refresh(); render(true); return; }
        if (node.hidden) return;
        if (msg.kind === "focus") { focusGroup(index); return; }
        if (msg.kind === "zoomWheel" && (msg.delta===-1 || msg.delta===1)) { zoom.wheel(msg.delta); return; }
        if (!active?.markdown || msg.revision !== active.revision) return;
        if (msg.kind === "tableDimensions") {
            if (msg.documentId===active.id) savePreviewTableSize(active.tableSizes,msg.key,msg.value);
        } else if (msg.kind === "outline" && Array.isArray(msg.items)) {
            readings = msg.items.filter(item => typeof item.title === "string" && Number.isInteger(item.depth)
                && Number.isInteger(item.line) && item.line>=0);
            if (focused===index) updateOutline();
        } else if (msg.kind === "sourceLine") {
            sourceLine(msg.value?.line,msg.value?.column);
        } else if (msg.kind === "toggleTask" && Number.isInteger(msg.value) && msg.value>=0) {
            const input = active.input, lines = input.value.split("\n"), line = lines[msg.value];
            if (line===undefined) return;
            const changed = line.replace(/^(\s*(?:>\s*)*(?:[-+*]|\d+[.)])\s+\[)([ xX])(\])/,(_m,a,b,c)=>a+(b===" "?"x":" ")+c);
            if (line===changed) return;
            let start=0;
            for (let i=0;i<msg.value;i++) start+=lines[i].length+1;
            input.setRangeText(changed,start,start+line.length,"preserve");
            dirty(active); render();
        } else if (msg.kind === "plantuml" && typeof msg.source === "string" && Number.isInteger(msg.id)) {
            const result = await window.prism.plantuml(msg.source,msg.revision);
            toPreview({kind:"diagramResult",id:msg.id,result});
        }
    }
    window.addEventListener("message",receive);
    node.addEventListener("pointerdown",()=>focusGroup(index));
    node.addEventListener("focusin",()=>focusGroup(index));
    return {node,tabbar,reading,editing,sync,setDocument,positionEditor,
        get active() { return active; },
        get headings() { return readings; },
        load() {
            if (!loaded) { loaded = true; frame.src = "prism://preview/Preview.html"; }
        },
        changeMode(mode) {
            if (active?.markdown) { active.view=mode; setMode(mode); render(); }
        },
        focus() {
            if (shell.dataset.view==="reading") active?.label.focus();
            else active?.input.focus();
        },
        jump(line) {
            if (shell.dataset.view!=="reading") sourceLine(line,0);
            if (shell.dataset.view!=="source") toPreview({kind:"jump",line});
        }
    };
}

const groups = [createGroup($("left-group"),0),createGroup($("right-group"),1)];
groups[0].load();
for (const [index,group] of groups.entries()) {
    group.tabbar.addEventListener("dragover",event=>{
        if (!grouped || !draggedTab || draggedTab.group===index) return;
        event.preventDefault();
        event.dataTransfer.dropEffect="move";
        group.tabbar.classList.add("drop-target");
    });
    group.tabbar.addEventListener("dragleave",event=>{
        if (!group.tabbar.contains(event.relatedTarget)) group.tabbar.classList.remove("drop-target");
    });
    group.tabbar.addEventListener("drop",event=>{
        group.tabbar.classList.remove("drop-target");
        if (!grouped || !draggedTab || draggedTab.group===index) return;
        event.preventDefault();
        const doc=draggedTab;
        draggedTab=null;
        fileAction(()=>window.prism.move(doc.id),true);
    });
}

function updateOutline() {
    const group = groups[focused];
    outline.replaceChildren(new Option("Оглавление",""));
    for (const item of group.headings) {
        outline.add(new Option(" ".repeat(Math.max(0,Math.min(5,item.depth-1))*2)+item.title,String(item.line)));
    }
    outline.disabled = !group.active?.markdown || outline.options.length<2;
}
function updateHeader() {
    const group = groups[focused], doc = group.active;
    const mode = doc?.markdown ? doc.view : "source";
    for (const button of modes) {
        button.disabled = !doc?.markdown && button.dataset.view!=="source";
        button.setAttribute("aria-pressed",String(button.dataset.view===mode));
    }
    rulerButton.disabled = !doc?.markdown;
    rulerButton.setAttribute("aria-pressed",String(group.reading.visible));
    $("workspace-move").disabled = !grouped || !doc;
    $("workspace-split").setAttribute("aria-pressed",String(grouped));
    $("workspace-split").title = grouped ? "Объединить группы, сохранив вкладки" : "Разделить рабочую область на две группы";
    $("filename").textContent = doc?.label.textContent ?? "";
    document.title = "Prism · "+$("filename").textContent;
    updateOutline();
}
function focusGroup(index) {
    if (workspaceReplacing) return;
    if (index===1 && !grouped) return;
    if (focused===index && groups[index].node.dataset.focused==="true") return;
    focused=index;
    groups.forEach((group,i)=>group.node.dataset.focused=String(i===index));
    updateHeader();
}
function dirty(doc) {
    const changed = doc.input.value !== doc.savedText;
    doc.label.textContent = doc.name+(changed?" •":"");
    window.prism.dirty(doc.id,changed);
    if (groups[focused].active===doc) {
        $("filename").textContent=doc.label.textContent;
        document.title="Prism · "+doc.label.textContent;
    }
}
function workspaceDirty() {
    return [...docs.values()].filter(doc=>doc.savedText!==undefined && doc.input.value!==doc.savedText).map(doc=>doc.id);
}
for (const name of ["keydown","pointerdown","click","paste","drop"]) {
    document.addEventListener(name,event=>{
        if (workspaceReplacing) { event.preventDefault(); event.stopImmediatePropagation(); }
    },true);
}
function workspaceBeginReplacement() {
    if (!searchDialog.open || !operation || searchDialog.getAttribute("aria-busy")!=="true") {
        throw new Error("Предпросмотр замены больше не открыт.");
    }
    workspaceReplacing=true;
    searchDialog.close();
}

function workspaceReplaceTab(id,before,edit,savedText,revision,markdown) {
    const doc=docs.get(id);
    if (!workspaceReplacing || !doc) return false;
    const input=doc.input;
    if (doc.savedText===undefined) {
        if (before!==savedText) return false;
        input.value=savedText;
        Object.assign(doc,{savedText,revision,markdown});
    }
    if (input.value!==before) return false;
    const hidden=input.hidden, selected=[input.selectionStart,input.selectionEnd,input.selectionDirection];
    if (hidden) {
        input.classList.add("workspace-edit-target");
        input.hidden=false;
    }
    try {
        groups[doc.group].editing.replaceWorkspaceRange(input,edit);
        return input.value===before.slice(0,edit.from)+edit.text+before.slice(edit.to);
    } finally {
        if (hidden) {
            input.hidden=true;
            input.classList.remove("workspace-edit-target");
        }
        input.setSelectionRange(...selected);
    }
}
function workspaceTab(id) {
    const doc=docs.get(id);
    if (!doc) return null;
    // A background tab from multi-open has an empty placeholder until first activation.
    if (doc.savedText === undefined) return {initialized:false};
    return {initialized:true,text:doc.input.value,restore:{view:doc.view,start:doc.input.selectionStart,end:doc.input.selectionEnd}};
}
window.prism.onSaved((id,text)=>{
    const doc=docs.get(id);
    if (!doc) return;
    doc.savedText=text;
    dirty(doc);
});
window.prism.onNotice((text,state)=>{if (state) accept(state,false); status.textContent=text;});
function savePreviewTableSize(sizes,key,value) {
    if (typeof key!=="string" || !/^[0-9a-f]{16}$/.test(key)) return;
    if (value===null) { sizes.delete(key); return; }
    const bounds=(list,max)=>Array.isArray(list) && list.length<=max &&
        list.every(size=>Number.isFinite(size) && size>=0 && size<=16384);
    if (!value || !bounds(value.heights,512) || (value.widths!==null && !bounds(value.widths,128))) return;
    if (!sizes.has(key) && sizes.size>=64) sizes.delete(sizes.keys().next().value);
    sizes.set(key,{widths:value.widths,heights:value.heights});
}

function makeDocument(item) {
    const input=editorTemplate.cloneNode(false);
    input.dataset.document=item.id;
    input.hidden=true;
    $("buffers").append(input);
    const tab=document.createElement("div"), label=document.createElement("button"), close=document.createElement("button");
    tab.className="tab"; close.textContent="×";
    tab.append(label,close);
    const doc={id:item.id,input,tab,label,close,name:item.name,group:item.group,view:"split",tableSizes:new Map()};
    label.draggable=true;
    label.addEventListener("dragstart",event=>{
        if (!grouped) { event.preventDefault(); return; }
        draggedTab=doc;
        event.dataTransfer.effectAllowed="move";
        event.dataTransfer.setData("application/x-prism-workspace-tab",String(doc.id));
    });
    label.addEventListener("dragend",()=>{
        draggedTab=null;
        groups.forEach(group=>group.tabbar.classList.remove("drop-target"));
    });
    label.addEventListener("click",()=>fileAction(()=>window.prism.activate(doc.id),true));
    close.addEventListener("click",()=>fileAction(()=>window.prism.close(doc.id),true));
    input.addEventListener("input",()=>{ dirty(doc); groups[doc.group].sync(true); });
    for (const event of ["pointerdown","focusin"]) input.addEventListener(event,()=>focusGroup(doc.group));
    for (const event of ["click","keyup","scroll"]) {
        input.addEventListener(event,()=>{ if (groups[doc.group].active===doc) groups[doc.group].sync(); });
    }
    return doc;
}

function accept(state,takeFocus) {
    const wanted = new Set(state.tabs.map(item=>item.id));
    for (const [id,doc] of docs) {
        if (!wanted.has(id)) { doc.input.remove(); doc.tab.remove(); docs.delete(id); }
    }
    for (const item of state.tabs) {
        if (!docs.has(item.id)) docs.set(item.id,makeDocument(item));
        const doc=docs.get(item.id);
        doc.group=item.group;
        doc.input.dataset.group=String(item.group);
        doc.input.className=item.group===0?"left-buffer":"right-buffer";
        doc.name=item.name;
        doc.label.title=item.name;
        doc.close.setAttribute("aria-label","Закрыть "+item.name);
        place(groups[item.group].tabbar,doc.tab);
    }
    grouped=!!state.groups[1];
    workspace.dataset.split=String(grouped);
    groups[1].node.hidden=!grouped;
    divider.hidden=!grouped;
    if (grouped) groups[1].load();
    const visible = new Set(state.groups.filter(Boolean).map(data=>data.id));
    for (const doc of docs.values()) {
        doc.input.dataset.active=String(visible.has(doc.id));
        if (!visible.has(doc.id)) doc.input.hidden=true;
        doc.label.setAttribute("aria-current",String(visible.has(doc.id)));
    }
    state.groups.forEach((data,index)=>{
        const doc=data ? docs.get(data.id) : null;
        if (doc) {
            if (doc.savedText===undefined) {
                doc.input.value=data.text;
                if (data.restore) {
                    doc.view=data.restore.view;
                    doc.input.setSelectionRange(data.restore.start,data.restore.end);
                }
            }
            doc.savedText=data.text;
            doc.revision=data.revision;
            doc.markdown=data.markdown;
        }
        groups[index].setDocument(doc);
    });
    for (const item of state.tabs) {
        const doc=docs.get(item.id);
        doc.label.textContent=item.name+((doc.savedText===undefined ? item.dirty : doc.input.value!==doc.savedText)?" •":"");
        if (visible.has(doc.id)) dirty(doc);
    }
    focusGroup(takeFocus ? state.focus : grouped ? focused : 0);
    updateHeader();
    if (takeFocus) groups[focused].focus();
}
async function fileAction(action,takeFocus = false,done = "") {
    if (operation) return;
    operation = true;
    openButton.disabled = saveButton.disabled = saveAllButton.disabled = true;
    try {
        const result=await action();
        if (result?.error) {status.textContent=result.error; return;}
        if (result) {accept(result,takeFocus); status.textContent=result.warning || done;}
    } catch (error) {status.textContent=error.message;}
    finally {operation=false; openButton.disabled=saveButton.disabled=saveAllButton.disabled=false;}
}
const open = format=>fileAction(()=>window.prism.open(focused,format),true);
const searchDialog = $("workspace-search"), searchForm = searchDialog.querySelector("form");
const searchFields = searchForm.elements, searchStatus = $("workspace-search-status"), searchResults = $("workspace-search-results");
const replacementPanel=$("workspace-replacement"), replacementFiles=$("workspace-replacement-files");
const replacementRows=$("workspace-replacement-details"), replacementFailures=$("workspace-replacement-failures");
let replacementPreview;
function searchOnDisk() { return searchFields.scope.value!=="tabs" && searchFields.diskOnly.checked; }
function replaceButtons() {
    const busy=searchDialog.getAttribute("aria-busy")==="true", plan=replacementPreview;
    $("workspace-replace-preview").disabled=busy || searchOnDisk();
    $("workspace-replacement-apply").disabled=busy || !plan?.selected.size;
    $("workspace-replacement-prev").disabled=busy || !plan || plan.page<=0;
    $("workspace-replacement-next").disabled=busy || !plan || (plan.page+1)*20>=plan.files[plan.index]?.count;
}
function clearReplacement() {
    replacementPreview=undefined;
    replacementPanel.hidden=true;
    replacementFiles.replaceChildren();
    replacementRows.replaceChildren();
    replacementFailures.hidden=true;
    replacementFailures.replaceChildren();
    searchResults.hidden=false;
    replaceButtons();
}
function regexOptions() {
    return {regex:searchFields.regex.checked,multiline:searchFields.multiline.checked,dotAll:searchFields.dotAll.checked};
}
function showRegexOptions() {
    $("workspace-regex-options").hidden=!searchFields.regex.checked;
    searchFields.replacement.placeholder=searchFields.regex.checked ? "$0 — совпадение, $1 — группа" : "Пустое поле удаляет совпадения";
}
function searchArgs() {
    const {scope,query,matchCase,wholeWord,recursive,filter,project}=searchFields;
    return [scope.value,query.value,matchCase.checked,wholeWord.checked,recursive.checked,filter.value,searchOnDisk(),project.value];
}
function searchBusy(value) {
    for (const control of searchFields) control.disabled = value;
    for (const button of searchResults.querySelectorAll("button")) button.disabled = value;
    searchDialog.setAttribute("aria-busy", String(value));
    replaceButtons();
}
const projectStatus = $("workspace-project-status");
let projects = [];
function projectOptions(preferred = searchFields.project.value) {
    searchFields.project.replaceChildren(...projects.map(project=>new Option(project.name,project.id)));
    if (!projects.length) searchFields.project.add(new Option("Нет проектов",""));
    if (projects.some(project=>project.id===preferred)) searchFields.project.value=preferred;
    showProjectFiles();
}
function showProjectFiles() {
    const project = projects.find(item=>item.id===searchFields.project.value);
    searchFields.projectFile.replaceChildren(...(project?.files || []).map(file=>{
        const option = new Option(file.split(/[\\/]/).at(-1),file);
        option.title = file;
        return option;
    }));
    projectStatus.textContent = project ? "Файлов: "+project.files.length : "Создайте список и добавьте файлы.";
}
async function loadProjectOptions() {
    searchBusy(true);
    try {
        const response = await window.prism.projects();
        if (response?.error) throw new Error(response.error);
        projects = response.projects;
        projectOptions();
        if (!projects.length) $("workspace-project-manager").open=true;
    } catch (error) { searchStatus.textContent=error.message; }
    finally { searchBusy(false); }
}
async function changeProject(action) {
    if (operation || searchDialog.getAttribute("aria-busy")==="true") return;
    const value = action==="create" ? searchFields.projectName.value : searchFields.projectFile.value;
    searchBusy(true);
    try {
        const response = await window.prism.editProject(action,searchFields.project.value,value);
        if (response?.error) throw new Error(response.error);
        if (!response) return;
        projects = response.projects;
        clearReplacement();
        projectOptions(response.selected);
        if (action==="create") searchFields.projectName.value="";
    } catch (error) { projectStatus.textContent=error.message; }
    finally { searchBusy(false); }
}
function openWorkspaceSearch(doc,manageProjects=false) {
    if (operation || searchDialog.open) return;
    clearReplacement();
    const value = doc?.input.value.slice(doc.input.selectionStart,doc.input.selectionEnd);
    if (value && value.length<=256 && !value.includes("\n")) searchFields.query.value = value;
    searchDialog.showModal();
    if (manageProjects) {
        searchFields.scope.value="project";
        $("workspace-project-manager").open=true;
    }
    updateSearchScope();
    showRegexOptions();
    searchFields.query.select();
}
function updateSearchScope() {
    const scope = searchFields.scope.value;
    $("workspace-project-options").hidden = scope!=="project";
    $("workspace-filter-option").hidden = scope!=="folder" && scope!=="project";
    $("workspace-recursive-option").hidden = scope!=="folder";
    $("workspace-disk-option").hidden = scope==="tabs";
    if (scope==="project") loadProjectOptions();
    replaceButtons();
}
searchFields.scope.addEventListener("change",updateSearchScope);
searchFields.project.addEventListener("change",showProjectFiles);
searchFields.projectName.addEventListener("keydown",event=>{
    if (event.key==="Enter" && !event.isComposing) {event.preventDefault(); changeProject("create");}
});
for (const button of searchDialog.querySelectorAll("[data-project-action]")) {
    button.addEventListener("click",()=>changeProject(button.dataset.projectAction));
}
$("workspace-search-close").addEventListener("click",()=>searchDialog.close());
searchDialog.addEventListener("cancel",event=>{
    if (searchDialog.getAttribute("aria-busy")==="true") event.preventDefault();
});
searchForm.addEventListener("submit",async event=>{
    event.preventDefault();
    if (operation || searchDialog.getAttribute("aria-busy")==="true") return;
    clearReplacement();
    const savedOnly = searchOnDisk();
    const args = searchArgs();
    const previous = searchResults.childElementCount ? " Предыдущие результаты сохранены." : "";
    searchStatus.textContent = "Поиск…";
    searchBusy(true);
    try {
        const response = await window.prism.search(...args,undefined,regexOptions());
        if (!response) { searchStatus.textContent="Поиск отменён." + previous; return; }
        if (response.error) throw new Error(response.error);
        const {generation,hits,limited,skipped} = response;
        searchResults.replaceChildren();
        searchStatus.textContent = (savedOnly ? "На диске · " : "") + "Совпадений: "+hits.length+
            (skipped ? ". Пропущено: "+skipped : "")+(limited ? ". Достигнут предел поиска; сузьте область." : "");
        hits.forEach((hit,index)=>{
            const item = document.createElement("li"), button = document.createElement("button");
            button.type = "button";
            button.textContent = hit.name+":"+hit.line+":"+hit.column+"  "+hit.snippet;
            if (hit.file) button.title = hit.file;
            button.addEventListener("click",()=>goToSearchHit(generation,index));
            item.append(button); searchResults.append(item);
        });
    } catch (error) { searchStatus.textContent=error.message + previous; }
    finally { searchBusy(false); }
});
const replacementInputs=new Set(["scope","query","matchCase","wholeWord","recursive","filter","diskOnly","project","replacement","regex","multiline","dotAll"]);
for (const event of ["input","change"]) searchForm.addEventListener(event,({target})=>{
    if (replacementInputs.has(target.name)) clearReplacement();
    if (target.name==="regex") showRegexOptions();
});
function renderReplacementDetails({hits}) {
    replacementRows.replaceChildren(...hits.map(hit=>{
        const item=document.createElement("li"), heading=document.createElement("strong");
        heading.textContent="Строка "+hit.line+", столбец "+hit.column;
        item.append(heading);
        for (const [label,text,empty] of [["До: ",hit.value," (пустое совпадение) "],["После: ",hit.after," (удалено) "]]) {
            const row=document.createElement("div"), context=document.createElement("code"), change=document.createElement("mark");
            change.textContent=text || empty;
            context.append(hit.beforeContext,change,hit.afterContext);
            row.append(label,context);
            item.append(row);
        }
        return item;
    }));
}
async function showReplacementDetails(index,page) {
    const plan=replacementPreview;
    if (!plan) return;
    searchBusy(true);
    try {
        const result=await window.prism.replacementDetails(plan.id,index,page);
        if (!result || result.error) throw new Error(result?.error || "Предпросмотр недоступен.");
        plan.index=index;
        plan.page=page;
        renderReplacementDetails(result);
        for (const button of replacementFiles.querySelectorAll("button")) {
            button.setAttribute("aria-pressed",String(Number(button.value)===index));
        }
    } catch (error) { searchStatus.textContent=error.message; }
    finally { searchBusy(false); }
}
async function previewReplacement() {
    if (operation || searchOnDisk() || searchDialog.getAttribute("aria-busy")==="true") return;
    clearReplacement();
    searchBusy(true);
    searchStatus.textContent="Построение предпросмотра…";
    try {
        const result=await window.prism.search(...searchArgs(),searchFields.replacement.value,regexOptions());
        if (!result) { searchStatus.textContent="Предпросмотр отменён."; return; }
        if (result.error) throw new Error(result.error);
        const blocked=result.files.filter(file=>file.blocked).length;
        searchStatus.textContent="Замен доступно: "+result.eligible+" · файлов: "+(result.files.length-blocked)+
            (blocked ? " · недоступно: "+blocked : "")+(result.skipped ? " · не прочитано: "+result.skipped : "");
        if (!result.files.length) return;
        replacementPreview={...result,selected:new Set(),index:0,page:0};
        searchResults.hidden=true;
        replacementPanel.hidden=false;
        for (const [index,file] of result.files.entries()) {
            const row=document.createElement("li"), check=document.createElement("input"), show=document.createElement("button");
            check.type="checkbox";
            check.setAttribute("aria-label","Отметить "+(file.file || file.name));
            check.addEventListener("change",()=>{
                const selected=replacementPreview?.selected;
                if (check.checked) selected?.add(index); else selected?.delete(index);
                replaceButtons();
            });
            show.type="button";
            show.value=index;
            show.textContent=file.name+" · "+file.count+" · "+(file.blocked || (file.saveAs ? "вкладка, только «Сохранить как…»" :
                file.open ? "вкладка" : "запись на диск"));
            show.title=file.file || file.name;
            show.addEventListener("click",()=>showReplacementDetails(index,0));
            if (!file.blocked) row.append(check);
            row.append(show);
            replacementFiles.append(row);
        }
        await showReplacementDetails(0,0);
    } catch (error) { searchStatus.textContent=error.message; }
    finally { searchBusy(false); }
}
async function applyReplacement() {
    const plan=replacementPreview;
    if (operation || !plan?.selected.size || searchDialog.getAttribute("aria-busy")==="true") return;
    operation=true;
    searchBusy(true);
    try {
        const result=await window.prism.replaceWorkspace(plan.id,[...plan.selected]);
        if (!result) return; // Confirmation cancelled; keep the exact checked plan.
        if (result.error) throw new Error(result.error);
        clearReplacement();
        const message="Вкладок изменено: "+result.edited+" · записано на диск: "+result.written+" · пропущено: "+result.failed.length;
        searchStatus.textContent=status.textContent=message;
        replacementFailures.hidden=!result.failed.length;
        for (const {file,name,message} of result.failed) {
            const item=document.createElement("li");
            item.textContent=name+" — "+message;
            if (file) item.title=file;
            replacementFailures.append(item);
        }
    } catch (error) { searchStatus.textContent=error.message; }
    finally {
        if (workspaceReplacing) {
            workspaceReplacing=false;
            groups[focused].focus();
            if (!searchDialog.open) searchDialog.showModal();
        }
        operation=false;
        searchBusy(false);
    }
}
$("workspace-replace-preview").addEventListener("click",previewReplacement);
$("workspace-replacement-apply").addEventListener("click",applyReplacement);
$("workspace-replacement-prev").addEventListener("click",()=>showReplacementDetails(replacementPreview.index,replacementPreview.page-1));
$("workspace-replacement-next").addEventListener("click",()=>showReplacementDetails(replacementPreview.index,replacementPreview.page+1));

async function goToSearchHit(generation,index) {
    if (operation || searchDialog.getAttribute("aria-busy")==="true") return;
    searchBusy(true);
    try {
        const response = await window.prism.jump(generation,index);
        if (!response || response.error) throw new Error(response?.error || "Редактор занят.");
        accept(response,true);
        const {id,start,value} = response.target, doc = docs.get(id);
        if (!doc || doc.input.value.slice(start,start+value.length)!==value) throw new Error("Текст изменился. Запустите поиск заново.");
        searchDialog.close();
        const group = groups[doc.group];
        if (doc.markdown && doc.view==="reading") {
            doc.view = "split"; group.setDocument(doc); updateHeader();
        }
        doc.input.focus();
        doc.input.setSelectionRange(start,start+value.length);
        const line = doc.input.value.slice(0,start).split("\n").length-1;
        doc.input.scrollTop = Math.max(0,line*parseFloat(getComputedStyle(doc.input).lineHeight)-doc.input.clientHeight/3);
        group.sync();
    } catch (error) { searchStatus.textContent=error.message; }
    finally { searchBusy(false); }
}
function command(name) {
    if (workspaceReplacing) return;
    if (hexDialog.open) {
        if (["save","saveAs","close"].includes(name)) runHex(name);
        return;
    }
    if (document.querySelector("dialog[open]")) return;
    if (name==="openHex") {
        if (!operation) runHex("open");
        return;
    }
    const group=groups[focused], doc=group.active;
    if (name==="workspaceSearch" || name==="projects") openWorkspaceSearch(doc,name==="projects");
    else if (name==="open") open();
    else if (name==="open1251") open("windows1251");
    else if (name==="new") fileAction(()=>window.prism.create(focused),true);
    else if (name==="split") fileAction(window.prism.split,true);
    else if (name==="move" && doc) fileAction(()=>window.prism.move(doc.id),true);
    else if (name==="saveAll") fileAction(window.prism.saveAll);
    else if (name==="reopen") fileAction(window.prism.reopen,true);
    else if (name==="close" && doc) fileAction(()=>window.prism.close(doc.id),true);
    else if (doc && (name==="save" || name==="saveAs" || name.startsWith("encoding:"))) {
        const text=doc.input.value;
        fileAction(()=>window.prism.save(doc.id,text,name!=="save",name.startsWith("encoding:")?name.slice(9):undefined),false,"Сохранено");
    } else if (name==="rulers" && doc?.markdown) {group.reading.toggle(); updateHeader();}
    else if (name==="numbers") {
        showNumbers=!showNumbers;
        localStorage.setItem("prism.lineNumbers",showNumbers?"1":"0");
        updateNumbers();
    } else if (!group.editing.command(name)) zoom.command(name);
}
function updateNumbers() {
    numbers.setAttribute("aria-pressed",String(showNumbers));
    groups.forEach(group=>{group.editing.setNumbers(showNumbers); group.positionEditor();});
}
for (const [id,name] of [["open","open"],["new","new"],["save","save"],["save-all","saveAll"],["workspace-split","split"],
    ["workspace-move","move"],["find","find"],["column-editor","columnEditor"],["numbers","numbers"],["ruler-toggle","rulers"]]) {
    $(id).addEventListener("click",()=>command(name));
}
saveAllButton.addEventListener("mousedown",event=>{
    if (document.activeElement?.matches("textarea[data-document]")) event.preventDefault();
});
for (const button of modes) button.addEventListener("click",()=>{
    groups[focused].changeMode(button.dataset.view); updateHeader();
});
$("go-to-line-close").addEventListener("click",()=>$("go-to-line").close());
window.prism.onCommand(command);
outline.addEventListener("change",()=>{
    if (outline.value!=="") groups[focused].jump(Number(outline.value));
    outline.selectedIndex=0;
});

let ratio = Number(localStorage.getItem("prism.workspace.divider") || 50);
function setRatio(value) {
    ratio=Number.isFinite(value)?Math.min(75,Math.max(25,value)):50;
    workspace.style.setProperty("--left-group-width",ratio+"fr");
    workspace.style.setProperty("--right-group-width",(100-ratio)+"fr");
    divider.setAttribute("aria-valuenow",String(Math.round(ratio)));
}
function saveRatio() { localStorage.setItem("prism.workspace.divider",String(ratio)); }
setRatio(ratio);
divider.addEventListener("pointerdown",event=>{
    if (event.button===0) divider.setPointerCapture(event.pointerId);
});
divider.addEventListener("pointermove",event=>{
    if (!divider.hasPointerCapture(event.pointerId)) return;
    const rect=workspace.getBoundingClientRect();
    if (rect.width>7) setRatio((event.clientX-rect.left-3.5)*100/(rect.width-7));
});
divider.addEventListener("lostpointercapture",saveRatio);
divider.addEventListener("dblclick",()=>{setRatio(50);saveRatio();});
divider.addEventListener("keydown",event=>{
    const step=event.shiftKey?10:2;
    const value={ArrowLeft:ratio-step,ArrowRight:ratio+step,Home:25,End:75}[event.key];
    if (value===undefined) return;
    event.preventDefault(); setRatio(value); saveRatio();
});

updateNumbers();
window.prism.initial().then(state=>{
    if (state.groups?.[0]) accept(state,true);
    if (state.error) status.textContent=state.error;
});
