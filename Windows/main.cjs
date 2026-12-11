"use strict";

const { app, BrowserWindow, Menu, dialog, clipboard, ipcMain, protocol, session } = require("electron");
const fs = require("node:fs/promises");
const path = require("node:path");
const os = require("node:os");
const { createHash, randomUUID } = require("node:crypto");
const { workspacePattern, replacementText, applyPatches, replacementLimit, replacementBudget, matches, folderEntries, fileLimit, resultLimit, byteBudget } = require("./workspace-search.cjs");
const {regexMatcher,WorkspaceMatchError} = require("./workspace-regex.cjs");
const { readFile, resolveLocal, decode, encode, formats, replaceFile, diagram, textLimit } = require("./files.cjs");

const {HexDocument,HexComparison,hexLimit} = require("./hex-document.cjs");

const editorURL = "prism://editor/index.html";
const previewURL = "prism://preview/Preview.html";
const resources = app.isPackaged ? process.resourcesPath : path.resolve(__dirname, "..");
const previewDir = app.isPackaged ? path.join(resources, "preview") : path.join(resources, "Resources");
const java = path.join(resources, app.isPackaged ? "java" : ".build/Java", "bin", process.platform === "win32" ? "java.exe" : "java");
const jar = path.join(previewDir, "Vendor", "plantuml-lgpl.jar");
const smoke = process.argv.includes("--check-preview");
if (smoke) app.disableHardwareAcceleration();

protocol.registerSchemesAsPrivileged([
    {scheme:"prism", privileges:{standard:true, secure:true, supportFetchAPI:true, codeCache:true}},
    {scheme:"rw-image", privileges:{standard:true, secure:true}}
]);

const editorAssets = new Set(["index.html","editor.js","editor.css","layout.js","editor-tools.js","hex-editor.js"]);
const types = {".html":"text/html; charset=utf-8", ".js":"text/javascript; charset=utf-8", ".css":"text/css; charset=utf-8",
    ".woff2":"font/woff2", ".png":"image/png", ".jpg":"image/jpeg", ".jpeg":"image/jpeg", ".gif":"image/gif",
    ".webp":"image/webp", ".svg":"image/svg+xml", ".bmp":"image/bmp"};
const imageExtensions = new Set([".png",".jpg",".jpeg",".gif",".webp",".svg",".bmp"]);
const markdownExtensions = ["md","markdown","mdown","mkd","mkdn"];
const filters = [{name:"Markdown и текст", extensions:[...markdownExtensions,"txt"]}, {name:"Все файлы", extensions:["*"]}];
let hex, hexComparison;
let win, current, revision = 0, busy = false, quitConfirmed = false, startupError;
let nextDocument = 0, focus = 0, searchGeneration = 0, searchHits = [], replacementPlan;
const documents = new Map(), selected = [null,null], closed = [], tabLimit = 32;
let diagramWork = Promise.resolve();
let pendingDiagrams = 0;

const respond = (body, type) => new Response(body, {
    headers:{"Content-Type":type,"X-Content-Type-Options":"nosniff","Cache-Control":"no-store"}
});
const missing = () => new Response(null, {status:404});

async function installProtocols() {
    await protocol.handle("prism", async ({url}) => {
        try {
            const uri = new URL(url);
            const resource = uri.pathname.slice(1);
            if (uri.host === "editor" && editorAssets.has(resource)) {
                return respond(await fs.readFile(path.join(__dirname, resource)), types[path.extname(resource)]);
            }
            if (uri.host !== "preview") return missing();
            if (resource === "preview-bridge.js") {
                return respond(await fs.readFile(path.join(__dirname, resource)), types[".js"]);
            }
            if (!["Preview.html","Preview.js"].includes(resource)
                && !/^Vendor\/(?:[\w.-]+\.js|KaTeX\/(?:katex\.min\.(?:css|js)|fonts\/[\w.-]+\.woff2))$/.test(resource)) return missing();
            const file = await fs.readFile(path.join(previewDir, resource));
            return respond(resource === "Preview.html"
                ? file.toString("utf8").replace('<script defer src="Preview.js">','<script defer src="preview-bridge.js"></script>\n  <script defer src="Preview.js">')
                : file, types[path.extname(resource)]);
        } catch { return missing(); }
    });
    await protocol.handle("rw-image", async ({url}) => {
        try {
            const uri = new URL(url);
            if (uri.host !== "document") return missing();
            const tab = previewDocument(uri.searchParams.get("view"));
            const file = await resolveLocal(tab?.root,uri.searchParams.get("path"));
            const ext = path.extname(file).toLowerCase();
            return imageExtensions.has(ext) ? respond(await readFile(file, 8 * 1024 * 1024), types[ext]) : missing();
        } catch { return missing(); }
    });
}

async function fromDisk(file, requested) {
    const real = await fs.realpath(file);
    const original = await readFile(real, textLimit);
    const decoded = decode(original,requested);
    return {...decoded, file:real, root:path.dirname(real), original};
}

function previewDocument(token) {
    return selected.map(id => documents.get(id)).find(tab => tab && String(tab.revision) === String(token));
}
function activate(document) {
    current = document;
    focus = document.group;
    selected[focus] = document.id;
}
function add(document,group=0) {
    const tab = {...document, id:++nextDocument, group, revision:++revision, dirty:false};
    documents.set(tab.id,tab);
    activate(tab);
    return tab;
}
function blank(group=0) { add({text:"",encoding:"utf8",eol:"\n"},group); }
function samePath(a,b) { return a && b && path.relative(a,b) === ""; }
function title(document) { return document.file ? path.basename(document.file) : "Без названия"; }
function groupExists(group) { return group === 0 || (group === 1 && selected[1] !== null); }
function members(group) { return [...documents.values()].filter(tab => tab.group === group); }
function state() {
    return {focus, groups:selected.map(id => {
        const tab = documents.get(id);
        if (!tab) return null;
        return {id:tab.id, text:tab.text, revision:tab.revision, restore:tab.restore,
            markdown:!tab.file || markdownExtensions.includes(path.extname(tab.file).slice(1).toLowerCase())};
    }), tabs:[...documents.values()].map(tab => ({id:tab.id,group:tab.group,name:title(tab),dirty:tab.dirty})),error:startupError};
}

async function closeChoice(tab) {
    const message = tab ? "Есть несохранённые правки: "+title(tab) : "Есть вкладки с несохранёнными правками.";
    const {response} = await dialog.showMessageBox(win,{type:"warning",message,
        buttons:[tab ? "Сохранить" : "Сохранить всё","Не сохранять","Отмена"],defaultId:0,cancelId:2,noLink:true});
    return response;
}

function readWorkspace(expression) {
    if (!win || win.isDestroyed() || win.webContents.getURL() !== editorURL) throw new Error("Редактор недоступен.");
    return win.webContents.executeJavaScript(expression);
}
function liveTab(id) {
    if (!Number.isSafeInteger(id) || !documents.has(id)) return null;
    return readWorkspace("workspaceTab("+id+")");
}
async function liveDirty() {
    const ids = await readWorkspace("workspaceDirty()");
    return ids.map(id=>documents.get(id)).filter(Boolean);
}
async function saveBatch(tabs) {
    let count = 0;
    for (const tab of tabs) {
        try {
            const live = await liveTab(tab.id);
            if (!live?.initialized) throw new Error("Вкладка недоступна.");
            if (live.text === tab.text) continue;
            if (!await saveDocument(tab,live.text)) return {count,warning:"Сохранение отменено: "+title(tab)};
            count++;
        } catch (error) { return {count,warning:title(tab)+": "+error.message}; }
    }
    return {count};
}
function batchMessage({count,warning}) {
    return "Сохранено файлов: "+count+(warning ? ". "+warning : "");
}

function trusted(event) {
    return win && event.sender === win.webContents && event.senderFrame === win.webContents.mainFrame
        && event.senderFrame.url === editorURL;
}

function handle(channel, action) {
    ipcMain.handle("prism:" + channel, async (event, ...args) => {
        if (!trusted(event)) throw new Error("Недоступная команда.");
        try { return await action(...args); }
        catch (error) { return {error:error.message || "Не удалось выполнить команду."}; }
    });
}

async function fileAction(action) {
    if (busy) return null;
    busy = true;
    try { return await action(); } finally { busy = false; }
}

async function saveDocument(current, text, as = false, selectedEncoding) {
    if (selectedEncoding !== undefined && (as !== true || !formats.has(selectedEncoding))) throw new Error("Неизвестная кодировка.");
    if (typeof text !== "string") throw new Error("Недопустимый текст.");
    // All supported encodings need at least one byte per normalized UTF-16 code unit.
    if (text.length > textLimit) throw new Error("Размер файла превышает 4 МБ.");
    if (/\0|\r/.test(text)) throw new Error("Недопустимый текст.");
    let file = current.file;
    if (!file || as === true) {
        const result = await dialog.showSaveDialog(win, {filters,defaultPath:file || "Без названия.md"});
        if (result.canceled) return null;
        file = result.filePath;
    }
    const target = path.join(await fs.realpath(path.dirname(file)), path.basename(file));
    const same = samePath(current.file,target);
    if (samePath(hex?.file,target) || [...documents.values()].some(tab => tab!==current && samePath(tab.file,target))) {
        throw new Error("Этот файл уже открыт в другой вкладке.");
    }
    const encoding = selectedEncoding ?? current.encoding;
    if (same && current.eol === null && (text !== current.text || encoding !== current.encoding)) {
        throw new Error("Смешанные окончания строк. Сохраните копию через «Сохранить как…».");
    }
    const eol = current.eol || "\n";
    // Capture the exact on-disk bytes for both overwrite paths.
    const expected = same ? current.original : await readFile(target, textLimit).catch(error => {
        if (error.code === "ENOENT") return null;
        throw error;
    });
    const preserved = same && text === current.text && encoding === current.encoding;
    const bytes = preserved ? current.original
        : encode(text,encoding,eol);
    if (bytes.length > textLimit) throw new Error("Размер файла превышает 4 МБ.");
    await replaceFile(target, bytes, expected);
    Object.assign(current,{text, encoding, eol:preserved ? current.eol : eol, file:target,
        root:path.dirname(target),original:bytes,dirty:false,revision:++revision});
    win.webContents.send("prism:saved",current.id,text);
    return true;
}

const digest = value => createHash("sha256").update(value,typeof value==="string"?"utf16le":undefined).digest("hex");
const openedFile = file => [...documents.values()].find(tab=>samePath(tab.file,file));

async function openPaths(paths, group, requested) {
    const errors = [];
    let omitted = Math.max(0,paths.length-fileLimit);
    for (const file of paths.slice(0,fileLimit)) {
        try {
            const real = await fs.realpath(file);
            if (samePath(hex?.file,real)) throw new Error("Этот файл уже открыт в Hex-редакторе.");
            const existing = openedFile(real);
            if (existing) { activate(existing); continue; }
            if (documents.size >= tabLimit) throw new Error("Слишком много открытых вкладок.");
            const opened = await fromDisk(real,requested);
            const initial = documents.get(selected[group]);
            if (win && members(group).length === 1 && initial && !initial.file &&
                (await liveTab(initial.id))?.text === initial.text) documents.delete(initial.id);
            add(opened,group);
        } catch (error) {
            if (errors.length<10) errors.push(path.basename(file)+": "+error.message);
            else omitted++;
        }
    }
    if (omitted) errors.push("Пропущено путей: "+omitted);
    return errors.join("; ");
}

async function searchableTab(tab, requireLive = false) {
    const live = await liveTab(tab.id);
    if (!live || (requireLive && !live.initialized)) throw new Error("Вкладка недоступна.");
    const text = live.initialized ? live.text : tab.text;
    if (typeof text !== "string" || text.length > textLimit) throw new Error("Текст превышает лимит поиска.");
    return text;
}

const projectLimit = 32;
const projectPath = () => path.join(app.getPath("userData"), "workspace-projects.json");
const pathKey = file => process.platform==="win32" ? file.toLowerCase() : file;

async function readProjects() {
    let bytes;
    try { bytes = await readFile(projectPath(),textLimit); }
    catch (error) { if (error.code==="ENOENT") return {projects:[]}; throw error; }
    const projects = JSON.parse(bytes.toString("utf8"));
    if (!Array.isArray(projects) || projects.length>projectLimit || projects.some(project =>
        !project || typeof project.id!=="string" || typeof project.name!=="string" ||
        !Array.isArray(project.files) || project.files.length>fileLimit ||
        project.files.some(file=>typeof file!=="string" || !path.isAbsolute(file) || file.includes("\0")))) {
        throw new Error("Не удалось прочитать список проектов.");
    }
    return {projects,bytes};
}

async function editProjects(action,id,value) {
    const {projects,bytes} = await readProjects();
    let project = projects.find(item=>item.id===id);
    if (action==="create") {
        const name = typeof value==="string" ? value.trim() : "";
        if (!name || name.length>80 || /[\u0000-\u001f]/.test(name)) throw new Error("Введите название проекта (до 80 символов).");
        if (projects.some(item=>item.name.toLowerCase()===name.toLowerCase())) throw new Error("Это название уже используется.");
        if (projects.length>=projectLimit) throw new Error("Достигнут предел проектов: "+projectLimit+".");
        project = {id:randomUUID(),name,files:[]};
        projects.push(project);
    } else {
        if (!project) throw new Error("Выберите проект.");
        if (action==="add") {
            const {canceled,filePaths} = await dialog.showOpenDialog(win,{filters,properties:["openFile","multiSelections"]});
            if (canceled) return null;
            if (filePaths.length>fileLimit) throw new Error("Выберите не более "+fileLimit+" файлов.");
            const files = new Map(project.files.map(file=>[pathKey(file),file]));
            for (const candidate of filePaths) {
                const file = await fs.realpath(candidate);
                if ((await fs.stat(file)).isFile()) files.set(pathKey(file),file);
            }
            if (files.size>fileLimit) throw new Error("В проекте может быть не более "+fileLimit+" файлов.");
            project.files = [...files.values()];
        } else if (action==="remove") {
            const index = project.files.indexOf(value);
            if (index<0) throw new Error("Выберите файл проекта.");
            project.files.splice(index,1);
        } else if (action==="delete") {
            const {response} = await dialog.showMessageBox(win,{type:"question",message:"Удалить список «"+project.name+"»?",
                detail:"Файлы на диске останутся.",buttons:["Отмена","Удалить список"],defaultId:0,cancelId:0});
            if (response!==1) return null;
            projects.splice(projects.indexOf(project),1);
            project = null;
        } else throw new Error("Неизвестная команда проекта.");
    }
    const data = Buffer.from(JSON.stringify(projects),"utf8");
    if (data.length>textLimit) throw new Error("Список проектов слишком большой.");
    await fs.mkdir(app.getPath("userData"),{recursive:true});
    await replaceFile(projectPath(),data,bytes);
    return {projects,selected:project?.id};
}

function replacementBytes(before,edit,format,writeToDisk) {
    if (writeToDisk && format.eol===null) throw new Error("Смешанные окончания строк: откройте файл во вкладке и сохраните копию.");
    const updated=before.slice(0,edit.from)+edit.text+before.slice(edit.to);
    if (updated===before) throw new Error("Результат не меняет текст.");
    const bytes=encode(updated,format.encoding,format.eol ?? "\n");
    if (bytes.length>textLimit) throw new Error("После замены файл превысит 4 МБ в исходной кодировке.");
    return bytes;
}

async function searchWorkspace(scope, query, matchCase, wholeWord, recursive, filter, savedOnly, projectID, replacement, options) {
    const regex=options?.regex===true;
    const preview=replacement!==undefined;
    if (preview) {
        replacementPlan=undefined;
        replacement=replacementText(replacement,regex);
        if (savedOnly===true) throw new Error("Снимите отметку «Только версия на диске» для замены.");
    }
    const pattern=workspacePattern(query,matchCase===true,wholeWord===true,regex,options?.multiline===true,options?.dotAll===true);
    if (!["tabs","files","folder","project"].includes(scope)) throw new Error("Неизвестная область поиска.");
    if (typeof filter!=="string" || filter.length>256) throw new Error("Некорректный фильтр расширений.");
    const diskOnly = scope!=="tabs" && savedOnly===true;
    let items = [...documents.values()], skipped = 0, limited = false, remaining = byteBudget;
    const extensions = new Set((scope==="folder" || scope==="project" ? filter : "").toLowerCase()
        .split(/[ ,;]+/).filter(Boolean).map(ext=>ext.replace(/^(?:\*\.)?\.?/,"")));
    if ([...extensions].some(ext=>!ext || !/^[\p{L}\p{N}_+-]+$/u.test(ext))) throw new Error("Укажите расширения через пробел: md txt json.");
    if (scope==="project") {
        const {projects} = await readProjects();
        const project = projects.find(item=>item.id===projectID);
        if (!project?.files.length) throw new Error("Добавьте файлы в проект.");
        items = project.files.filter(file=>!extensions.size || extensions.has(path.extname(file).slice(1).toLowerCase()));
    } else if (scope!=="tabs") {
        const {canceled,filePaths} = await dialog.showOpenDialog(win,scope==="folder"
            ? {properties:["openDirectory"]} : {filters,properties:["openFile","multiSelections"]});
        if (canceled) return null;
        if (scope==="folder") {
            const listing = await folderEntries(await fs.realpath(filePaths[0]),recursive===true,extensions);
            ({paths:items,skipped,limited} = listing);
        } else items = filePaths;
    }
    const seen = new Set(), output = [], targets = [];
    let total=0, eligible=0, planBytes=replacementBudget;
    const worker=regex ? regexMatcher(pattern,replacement) : null;
    try {
        for (const item of items.slice(0,fileLimit)) {
            if (remaining<=0 || (!preview && output.length>=resultLimit)) { limited=true; break; }
            try {
                let file, missingTab;
                if (typeof item==="string") {
                    try { file = await fs.realpath(item); }
                    catch (error) {
                        if (scope!=="project" || diskOnly || error.code!=="ENOENT") throw error;
                        missingTab = openedFile(item);
                        if (!missingTab) throw error;
                        // A dangling link is not a missing file. Never follow it via the open buffer fallback.
                        const entry = await fs.lstat(item).catch(failure=>{
                            if (failure.code!=="ENOENT") throw failure;
                        });
                        if (entry) throw error;
                        file = item;
                    }
                } else file = item.file;
                if (scope==="project" && !samePath(item,file)) { skipped++; continue; }
                if (file && seen.has(pathKey(file))) continue;
                if (file) seen.add(pathKey(file));
                const opened = missingTab || (typeof item==="string" ? openedFile(file) : item);
                const tab = diskOnly ? null : opened;
                const encoding = !tab && opened?.encoding==="windows1251" ? "windows1251" : undefined;
                const onDisk = tab ? null : await fromDisk(file,encoding);
                if (scope==="project" && onDisk && !samePath(file,onDisk.file)) { skipped++; continue; }
                const text = tab ? await searchableTab(tab,!!missingTab) : onDisk.text;
                remaining -= onDisk ? onDisk.original.length : text.length*2;
                if (remaining<0) { limited=true; break; }
                const cap=preview ? replacementLimit-total+1 : resultLimit-output.length+1;
                let found, size;
                try {
                    ({hits:found,payload:size}=worker ? await worker.scan(text,cap) : matches(text,pattern,cap,replacement));
                } catch (error) { throw new WorkspaceMatchError(error.message); }
                if (!found.length) continue;
                const token = {id:tab?.id,file,encoding,hash:digest(onDisk ? onDisk.original : text)};
                const name=tab ? title(tab) : path.basename(file);
                if (preview) {
                    if (total+found.length>replacementLimit || (planBytes-=size)<0) { limited=true; break; }
                    total+=found.length;
                    const format=tab ?? onDisk;
                    let blocked;
                    try {
                        if (!tab && samePath(hex?.file,file)) throw new Error("Файл открыт в Hex-редакторе.");
                        const edit=applyPatches(text,found,textLimit);
                        replacementBytes(text,edit,format,!tab);
                    } catch (error) { blocked=error.message; }
                    if (!blocked) eligible+=found.length;
                    targets.push({...token,name,hits:found,encoding:format.encoding,blocked,saveAs:!!tab && format.eol===null});
                    continue;
                }
                for (const hit of found) {
                    if (output.length>=resultLimit) { limited=true; break; }
                    output.push({...hit,name,file});
                    targets.push({...token,start:hit.start,value:hit.value});
                }
            } catch (error) { if (error instanceof WorkspaceMatchError) throw error; skipped++; }
        }
    } finally { await worker?.close(); }
    if (preview) {
        if (limited || items.length>fileLimit) throw new Error("Предпросмотр неполный: превышен лимит файлов, текста или 20 000 замен. Сузьте область.");
        const id=randomUUID();
        replacementPlan={id,files:targets};
        return {id,total,eligible,skipped,files:targets.map(({name,file,id,hits,blocked,saveAs})=>({name,file,open:!!id,count:hits.length,blocked,saveAs}))};
    }
    searchHits = targets;
    return {generation:++searchGeneration, hits:output, skipped, limited:limited || items.length>fileLimit};
}

function replacementDetails(id,index,page) {
    const file=typeof id==="string" && replacementPlan?.id===id && Number.isSafeInteger(index) && replacementPlan.files[index];
    if (!file || !Number.isSafeInteger(page) || page<0 || page>=Math.ceil(file.hits.length/20)) {
        throw new Error("Постройте предпросмотр заново.");
    }
    return {hits:file.hits.slice(page*20,page*20+20)};
}

async function replaceWorkspace(id,indices) {
    const plan=replacementPlan;
    if (typeof id!=="string" || plan?.id!==id || !Array.isArray(indices) || !indices.length || indices.length>plan.files.length ||
        new Set(indices).size!==indices.length || indices.some(i=>!Number.isSafeInteger(i) || i<0 || i>=plan.files.length || plan.files[i].blocked)) {
        throw new Error("Создайте предпросмотр и отметьте файлы для замены.");
    }
    const files=indices.map(index=>plan.files[index]);
    const tabs=files.filter(item=>item.id).length, disk=files.length-tabs;
    const {response}=await dialog.showMessageBox(win,{type:"warning",message:"Применить замены?",
        detail:"Замены: "+files.reduce((sum,item)=>sum+item.hits.length,0)+". Вкладок без сохранения: "+tabs+
            ". Закрытых файлов с немедленной записью: "+disk+".",
        buttons:["Отмена","Применить"],defaultId:0,cancelId:0,noLink:true});
    if (response!==1) return null;
    replacementPlan=undefined;
    await readWorkspace("workspaceBeginReplacement()");
    const failed=[];
    let edited=0,written=0;
    const changed=()=>new Error("Файл или вкладка изменились после предпросмотра.");
    for (const item of files) {
        try {
            const tab=item.id ? documents.get(item.id) : null;
            if (item.id && (!tab || (item.file ? !samePath(item.file,tab.file) : tab.file) || tab.encoding!==item.encoding)) throw changed();
            if (!item.id && (openedFile(item.file) || samePath(hex?.file,item.file))) throw changed();
            const decoded=tab ? null : await fromDisk(item.file,item.encoding==="windows1251" ? item.encoding : undefined);
            if (decoded && (!samePath(decoded.file,item.file) || decoded.encoding!==item.encoding)) throw changed();
            const before=tab ? await searchableTab(tab) : decoded.text;
            if (digest(decoded ? decoded.original : before)!==item.hash) throw changed();
            const edit=applyPatches(before,item.hits,textLimit);
            const bytes=replacementBytes(before,edit,tab ?? decoded,!tab);
            if (tab) {
                const args=[tab.id,before,edit,tab.text,tab.revision,!tab.file || markdownExtensions.includes(path.extname(tab.file).slice(1).toLowerCase())];
                if (!await readWorkspace("workspaceReplaceTab("+args.map(value=>JSON.stringify(value)).join(",")+")")) throw changed();
                edited++;
            } else {
                if (!samePath(await fs.realpath(item.file),item.file)) throw changed();
                await replaceFile(item.file,bytes,decoded.original);
                written++;
            }
        } catch (error) { failed.push({name:item.name,file:item.file,message:error.message}); }
    }
    return {edited,written,failed};
}

async function jumpSearch(generation, index) {
    const hit = generation===searchGeneration && Number.isSafeInteger(index) && searchHits[index];
    if (!hit) throw new Error("Запустите поиск заново.");
    const changed = () => new Error("Файл или вкладка изменились. Запустите поиск заново.");
    let tab = documents.get(hit.id);
    if (hit.id) {
        if (!tab || (hit.file && !samePath(tab.file,hit.file)) || digest(await searchableTab(tab))!==hit.hash) throw changed();
    } else {
        const opened = await fromDisk(hit.file,hit.encoding);
        if (!samePath(opened.file,hit.file) || digest(opened.original)!==hit.hash) throw changed();
        tab = openedFile(opened.file);
        if (tab && await searchableTab(tab)!==opened.text) throw changed();
        if (!tab) {
            if (samePath(hex?.file,opened.file)) throw new Error("Этот файл уже открыт в Hex-редакторе.");
            if (documents.size>=tabLimit) throw new Error("Слишком много открытых вкладок.");
            tab = add(opened,focus);
        }
    }
    activate(tab);
    startupError = undefined;
    return {...state(),target:{id:tab.id, start:hit.start, value:hit.value}};
}

async function saveHex(saveAs) {
    let target=hex.file;
    if (saveAs) {
        const result=await dialog.showSaveDialog(win,{defaultPath:target, title:"Сохранить Hex как новый файл"});
        if (result.canceled) return false;
        target=path.join(await fs.realpath(path.dirname(result.filePath)),path.basename(result.filePath));
    } else {
        const real=await fs.realpath(target).catch(error=>{
            if (error.code!=="ENOENT") throw error;
        });
        if (!samePath(real,target)) throw new Error("Путь файла изменился. Сохраните правки в новый файл.");
    }
    if (openedFile(target)) throw new Error("Этот файл уже открыт в текстовой вкладке.");
    const same=samePath(target,hex.file);
    await replaceFile(target,hex.bytes,same ? hex.original : null,hexLimit);
    hex.saved(target);
    return true;
}

async function confirmHexClose() {
    if (!hex?.dirty) return true;
    const {response}=await dialog.showMessageBox(win,{type:"warning",message:"Есть несохранённые правки: "+path.basename(hex.file),
        buttons:["Сохранить","Не сохранять","Отмена"],defaultId:0,cancelId:2,noLink:true});
    return response===0 ? saveHex(false) : response===1;
}

async function hexAction(action,options={}) {
    if (action==="open") {
        if (hex) throw new Error("Сначала закройте текущий Hex-файл.");
        const {canceled,filePaths}=await dialog.showOpenDialog(win,{title:"Открыть файл в Hex",properties:["openFile"]});
        if (canceled) return null;
        const file=await fs.realpath(filePaths[0]);
        if (openedFile(file)) throw new Error("Файл уже открыт в текстовой вкладке. Закройте её перед открытием в Hex.");
        const bytes=await readFile(file,hexLimit);
        hex=new HexDocument(file,bytes);
        return hex.page(0,16);
    }
    if (!hex) throw new Error("Нет открытого Hex-файла.");
    if (action==="close") {
        if (!await confirmHexClose()) return null;
        hex=hexComparison=null;
        return {closed:true};
    }
    const {width,start,count,text}=options;
    const offset=options.view;
    // Validate the viewport before edits or writes, not after.
    if (![8,16,32].includes(width) || !Number.isSafeInteger(offset) || offset<0) throw new Error("Некорректное смещение.");
    if (action==="compare" && !hexComparison) {
        const {canceled,filePaths}=await dialog.showOpenDialog(win,{title:"Выбрать файл для сравнения байтов",properties:["openFile"]});
        if (canceled) return null;
        const file=await fs.realpath(filePaths[0]);
        const comparison=new HexComparison(hex,file,await readFile(file,hexLimit));
        const first=await comparison.difference(-1,1);
        hexComparison=comparison;
        return {...comparison.page(first ?? 0,width),selected:first ?? 0};
    }
    if (hexComparison) {
        if (action==="compareEnd") {
            hexComparison=null;
            return hex.page(offset,width);
        }
        if (action==="page") return hexComparison.page(offset,width);
        if (action==="diffPrevious" || action==="diffNext") {
            const found=await hexComparison.difference(start,action==="diffPrevious" ? -1 : 1);
            return found===null ? {edge:true} : {...hexComparison.page(found,width),selected:found};
        }
        throw new Error("Сравнение доступно только для просмотра.");
    }
    let selected;
    if (action==="edit") hex.edit(start,count,text);
    else if (action==="undo" || action==="redo") selected=hex.step(action==="redo");
    else if (action==="copy") { clipboard.writeText(hex.copy(start,count)); return {copied:true}; }
    else if (action==="find") {
        const found=hex.find(text,start);
        if (found.offset<0) return {notFound:true};
        return {...hex.page(found.offset,width),selected:found.offset,count:found.count};
    } else if (action==="save" || action==="saveAs") {
        if (!await saveHex(action==="saveAs")) return null;
    } else if (action!=="page") throw new Error("Неизвестная команда Hex.");
    return {...hex.page(selected ?? offset,width),selected};
}

function installIPC() {
    handle("hex", (action,options) => fileAction(()=>hexAction(action,options)));
    handle("initial", state);
    handle("text-clipboard", text => {
        if (text === undefined) {
            const value=clipboard.readText();
            if (value.length>textLimit || value.includes("\0")) throw new Error("Буфер обмена не содержит подходящий текст до 4 МБ.");
            return {text:value};
        }
        if (typeof text!=="string" || text.length>textLimit || text.includes("\0")) throw new Error("Недопустимый текст для копирования.");
        clipboard.writeText(text);
        return true;
    });
    handle("zoom", value => {
        if (typeof value !== "number" || !Number.isFinite(value) || value < 0.7 || value > 2.5) {
            throw new Error("Масштаб должен быть от 70 до 250 %.");
        }
        win.webContents.setZoomFactor(value);
        return win.webContents.getZoomFactor();
    });
    handle("new", group => fileAction(async () => {
        if (!groupExists(group)) return null;
        if (documents.size >= tabLimit) throw new Error("Слишком много открытых вкладок.");
        blank(group); startupError = undefined;
        return state();
    }));
    handle("split", () => fileAction(async () => {
        if (selected[1] !== null) {
            for (const tab of members(1)) tab.group = 0;
            selected[1] = null;
            // Keep the left document visible when merging groups; right tabs remain open.
            activate(documents.get(selected[0]));
        } else {
            if (documents.size >= tabLimit) throw new Error("Слишком много открытых вкладок.");
            blank(1);
        }
        startupError = undefined;
        return state();
    }));
    handle("move", id => fileAction(async () => {
        const tab = documents.get(id);
        if (!tab || selected[1] === null) return null;
        const from = tab.group, candidates = members(from).filter(peer => peer !== tab);
        if (from === 0 && !candidates.length) throw new Error("В левой группе должна остаться хотя бы одна вкладка.");
        if (selected[from] === id) selected[from] = candidates[0]?.id ?? null;
        tab.group = 1-from;
        activate(tab);
        return state();
    }));
    handle("activate", id => fileAction(async () => {
        const tab = documents.get(id);
        if (!tab) return null;
        activate(tab); startupError = undefined;
        return state();
    }));
    handle("close", id => fileAction(async () => {
        const tab = documents.get(id);
        if (!tab) return null;
        let live = await liveTab(id);
        if (!live) throw new Error("Вкладка недоступна.");
        if (live.initialized && live.text !== tab.text) {
            const choice = await closeChoice(tab);
            if (choice === 0) {
                live = await liveTab(id);
                if (!live?.initialized) throw new Error("Вкладка недоступна.");
                if (!await saveDocument(tab,live.text)) return null;
                live = await liveTab(id);
                if (!live?.initialized || live.text !== tab.text) return {...state(),warning:"После сохранения появились новые правки. Вкладка оставлена открытой."};
            } else if (choice !== 1) return null;
        }
        if (tab.file) {
            closed.push({file:tab.file,encoding:tab.encoding,group:tab.group,restore:live.restore});
            if (closed.length > tabLimit) closed.shift();
        }
        const group = tab.group, order = members(group), index = order.indexOf(tab);
        documents.delete(id);
        if (selected[group] === id) {
            const next = order[index+1] ?? order[index-1];
            if (next) activate(next);
            else {
                selected[group] = null;
                if (group === 0) blank(0);
                else activate(documents.get(selected[0]));
            }
        }
        startupError = undefined;
        return state();
    }));
    handle("reopen", () => fileAction(async () => {
        while (closed.length) {
            const entry = closed.at(-1);
            try {
                const real = await fs.realpath(entry.file);
                const existing = [...documents.values()].find(tab=>samePath(tab.file,real));
                if (existing) { closed.pop(); activate(existing); startupError=undefined; return state(); }
                const group = groupExists(entry.group) ? entry.group : focus;
                const initial = documents.get(selected[group]);
                const replaceBlank = members(group).length === 1 && initial && !initial.file && !initial.dirty;
                if (!replaceBlank && documents.size >= tabLimit) throw new Error("Слишком много открытых вкладок.");
                if (samePath(hex?.file,real)) throw new Error("Этот файл уже открыт в Hex-редакторе.");
                const opened = await fromDisk(real,entry.encoding === "windows1251" ? entry.encoding : undefined);
                if (replaceBlank && (await liveTab(initial.id))?.text === initial.text) documents.delete(initial.id);
                else if (documents.size >= tabLimit) throw new Error("Слишком много открытых вкладок.");
                closed.pop();
                add({...opened,restore:entry.restore},group);
                startupError = undefined;
                return state();
            } catch (error) {
                if (error.code !== "ENOENT") throw error;
                closed.pop();
            }
        }
        return {...state(),warning:"Нет недавно закрытых файлов."};
    }));
    handle("open", (group,requested) => fileAction(async () => {
        if (!groupExists(group)) return null;
        if (requested !== undefined && requested !== "windows1251") throw new Error("Неизвестная кодировка.");
        const {canceled,filePaths} = await dialog.showOpenDialog(win, {filters,properties:["openFile","multiSelections"]});
        if (canceled) return null;
        const warning = await openPaths(filePaths,group,requested);
        startupError = undefined;
        return {...state(),warning};
    }));
    handle("workspace-search", (...args) => fileAction(()=>searchWorkspace(...args)));
    handle("workspace-replacement-details", (id,index,page)=>replacementDetails(id,index,page));
    handle("workspace-replace", (id,indices)=>fileAction(()=>replaceWorkspace(id,indices)));
    handle("workspace-jump", (generation,index) => fileAction(()=>jumpSearch(generation,index)));
    handle("projects", async () => ({projects:(await readProjects()).projects}));
    handle("edit-project", (action,id,value) => fileAction(()=>editProjects(action,id,value)));
    handle("save", (id, text, as, selectedEncoding) => fileAction(async () => {
        const tab = documents.get(id);
        if (!tab || selected[tab.group] !== id) throw new Error("Активная вкладка изменилась.");
        return await saveDocument(tab,text,as,selectedEncoding) ? state() : null;
    }));
    handle("saveAll", () => fileAction(async () => {
        const result = await saveBatch(await liveDirty());
        return {...state(),warning:batchMessage(result)};
    }));
    ipcMain.on("prism:dirty", (event, id, value) => {
        if (trusted(event) && typeof value === "boolean" && documents.has(id)) documents.get(id).dirty = value;
    });
    handle("plantuml", (source, requested) => {
        const tab = Number.isSafeInteger(requested) && previewDocument(requested);
        if (!tab || pendingDiagrams >= 12) return {error:"Предпросмотр обновляется."};
        const root = tab.root;
        pendingDiagrams++;
        const work = diagramWork.then(async () => {
            if (previewDocument(requested) !== tab) throw new Error("Документ изменился.");
            return {svg:await diagram(source, root, java, jar)};
        });
        diagramWork = work.catch(() => {});
        return work.finally(() => { pendingDiagrams--; });
    });
}

function installMenu() {
    const command = name => () => win?.webContents.send("prism:command", name);
    Menu.setApplicationMenu(Menu.buildFromTemplate([
        {label:"Файл", submenu:[
            {label:"Новый",accelerator:"CmdOrCtrl+N",click:command("new")},
            {label:"Закрыть вкладку",accelerator:"CmdOrCtrl+W",click:command("close")},
            {label:"Открыть последнюю закрытую вкладку",accelerator:"CmdOrCtrl+Shift+T",click:command("reopen")},
            {label:"Открыть…", accelerator:"CmdOrCtrl+O", click:command("open")},
            {label:"Открыть в Windows-1251…",click:command("open1251")},
            {label:"Открыть в Hex…",click:command("openHex")},
            {label:"Проекты…",click:command("projects")},
            {label:"Сохранить", accelerator:"CmdOrCtrl+S", click:command("save")},
            {label:"Сохранить всё", click:command("saveAll")},
            {label:"Сохранить как…", accelerator:"CmdOrCtrl+Shift+S", click:command("saveAs")},
            {label:"Сохранить как в кодировке",submenu:[
                ["UTF-8","utf8"],["UTF-8 BOM","utf8bom"],["UTF-16 LE","utf16le"],["UTF-16 BE","utf16be"],["Windows-1251","windows1251"]
            ].map(([label,format]) => ({label:label+"…",click:command("encoding:"+format)}))},
            {type:"separator"}, {role:"quit", label:"Выйти"}
        ]},
        {label:"Правка", submenu:[{role:"undo", label:"Отменить"},{role:"redo",label:"Повторить"},
            {type:"separator"},{role:"cut",label:"Вырезать"},{role:"copy",label:"Копировать"},
            {role:"paste",label:"Вставить"},{role:"selectAll",label:"Выделить всё"},
            {type:"separator"},{label:"Найти и заменить…",accelerator:"CmdOrCtrl+F",click:command("find")},
            {label:"Поиск по вкладкам и файлам…",accelerator:"CmdOrCtrl+Shift+F",click:command("workspaceSearch")},
            {label:"Следующее совпадение",accelerator:"F3",click:command("findNext")},
            {label:"Предыдущее совпадение",accelerator:"Shift+F3",click:command("findPrev")},
            {label:"Перейти к строке…",accelerator:"CmdOrCtrl+G",click:command("goToLine")},
            {label:"Закладки",submenu:[
                {label:"Поставить или снять закладку",accelerator:"CmdOrCtrl+F2",click:command("bookmarkToggle")},
                {label:"Следующая закладка",accelerator:"F2",click:command("bookmarkNext")},
                {label:"Предыдущая закладка",accelerator:"Shift+F2",click:command("bookmarkPrevious")},
                {label:"Снять все закладки",click:command("bookmarkClear")},
                {label:"Инвертировать закладки",click:command("bookmarkInvert")},
                {type:"separator"},
                {label:"Копировать отмеченные строки",click:command("bookmark:copy")},
                {label:"Вырезать отмеченные строки",click:command("bookmark:cut")},
                {label:"Заменить отмеченные строки из буфера",click:command("bookmark:paste")},
                {label:"Удалить отмеченные строки",click:command("bookmark:remove")},
                {label:"Удалить неотмеченные строки",click:command("bookmark:removeUnmarked")}
            ]},
            {label:"Строки",submenu:[
                {label:"Переместить вверх",accelerator:"Alt+Up",click:command("moveUp")},
                {label:"Переместить вниз",accelerator:"Alt+Down",click:command("moveDown")},
                {label:"Дублировать",accelerator:"CmdOrCtrl+D",click:command("duplicate")},
                {label:"Удалить",accelerator:"CmdOrCtrl+Shift+K",click:command("deleteLines")},
                {label:"Объединить",click:command("joinLines")},
                {label:"Сортировать по возрастанию",click:command("sortLines")},
                {label:"Сортировать по убыванию",click:command("sortDown")},
                {label:"Сортировать целые числа",click:command("sortInteger")},
                {label:"Обратить порядок строк",click:command("reverseLines")},
                {label:"Удалить повторяющиеся строки",click:command("deduplicateLines")},
                {label:"Удалить завершающие пробелы",click:command("trimLines")}
            ]},
            {label:"Редактор столбца…",accelerator:"Alt+C",click:command("columnEditor")}
        ]},
        {label:"Вид", submenu:[
            {label:"Увеличить",accelerator:"CmdOrCtrl+Plus",click:command("zoomIn")},
            {label:"Уменьшить",accelerator:"CmdOrCtrl+-",click:command("zoomOut")},
            {label:"Масштаб 100 %",accelerator:"CmdOrCtrl+0",click:command("zoomReset")},
            {type:"separator"},
            {label:"Разделить рабочую область / объединить группы",accelerator:"CmdOrCtrl+Alt+S",click:command("split")},
            {label:"Перенести вкладку в другую группу",click:command("move")},
            {type:"separator"}, {label:"Номера строк",click:command("numbers")}, {label:"Линейки чтения",accelerator:"CmdOrCtrl+Shift+U",click:command("rulers")}
        ]}
    ]));
}

async function checkReadingControls(frame) {
    const sleep = () => new Promise(resolve => setTimeout(resolve,110));
    const zoomLabel = () => win.webContents.executeJavaScript("document.querySelector('#zoom-level').textContent");
    const start = win.webContents.getZoomFactor();
    const before = await zoomLabel();
    await win.webContents.executeJavaScript("document.querySelector('#buffers textarea[data-active=true]').dispatchEvent(new WheelEvent('wheel',{deltaY:-120,ctrlKey:true,bubbles:true,cancelable:true}))");
    await sleep();
    if (await zoomLabel() === before || win.webContents.getZoomFactor() <= start) throw new Error("Ctrl+wheel failed over source");
    await frame.executeJavaScript("document.body.dispatchEvent(new WheelEvent('wheel',{deltaY:-120,ctrlKey:true,bubbles:true,cancelable:true}))");
    await sleep();
    const zoomed = win.webContents.getZoomFactor();
    if (zoomed < start+0.19) throw new Error("Ctrl+wheel failed over preview");
    await frame.executeJavaScript("document.body.dispatchEvent(new WheelEvent('wheel',{deltaY:120,bubbles:true,cancelable:true}))");
    await sleep();
    if (Math.abs(win.webContents.getZoomFactor()-zoomed)>0.001) throw new Error("Plain wheel changed zoom");
    await win.webContents.executeJavaScript("document.querySelector('#ruler-toggle').click()");
    await win.webContents.executeJavaScript(
        "document.querySelector('[data-ui=ruler-left]').dispatchEvent(new KeyboardEvent('keydown',{key:'ArrowRight',shiftKey:true}));" +
        "document.querySelector('[data-ui=ruler-height]').dispatchEvent(new KeyboardEvent('keydown',{key:'ArrowUp',shiftKey:true}));");
    await sleep();
    const margins = await frame.executeJavaScript("document.documentElement.style.getPropertyValue('--reading-left')");
    const height = await win.webContents.executeJavaScript("document.querySelector('[data-ui=preview-surface]').style.getPropertyValue('--reading-height')");
    if (!margins.endsWith('%') || height !== "95%") throw new Error("Reading rulers did not reach preview");
    for (let attempt=0;attempt<80;attempt++) {
        const ready=await frame.executeJavaScript("document.querySelector('[data-diagram=plantuml] img')?.naturalWidth>0");
        if (ready) break;
        await sleep();
    }
    const diagramZoom = await frame.executeJavaScript(`(() => {
        const block = document.querySelector('[data-diagram=plantuml]');
        const image = block.querySelector('img');
        const view = block.querySelector('.diagram-view');
        const buttons = block.querySelectorAll('button');
        if (!image?.naturalWidth) return false;
        buttons[2].click();
        const initial = image.getBoundingClientRect().width;
        buttons[1].click(); buttons[1].click(); buttons[1].click(); buttons[1].click(); buttons[1].click();
        const enlarged = image.getBoundingClientRect().width;
        const overflow = view.scrollWidth > view.clientWidth;
        buttons[2].click();
        return initial>0 && enlarged>initial*1.9 && overflow && Math.abs(initial-image.getBoundingClientRect().width)<1;
    })()`);
    if (!diagramZoom) throw new Error("PlantUML did not grow and reset independently");
    const imageZoom = await frame.executeJavaScript(`(() => {
        const image = document.querySelector('img[alt="wide image"]');
        const block = image?.closest('.markdown-image-zoom');
        if (!block) return false;
        const view = block.querySelector('.diagram-view');
        const [minus, plus, fit] = block.querySelectorAll('button');
        const width = () => image.getBoundingClientRect().width;
        fit.click();
        const initial = width();
        image.dispatchEvent(new WheelEvent('wheel',{deltaY:-120,ctrlKey:true,bubbles:true,cancelable:true}));
        if (width() < initial * 1.2 || block.querySelector('output').textContent !== '125 %') return false;
        image.dispatchEvent(new WheelEvent('wheel',{deltaY:120,bubbles:true,cancelable:true}));
        if (block.querySelector('output').textContent !== '125 %') return false;
        minus.click();
        if (Math.abs(width() - initial) >= 1) return false;
        plus.click(); plus.click(); plus.click();
        if (width() < initial * 1.9 || view.scrollWidth <= view.clientWidth) return false;
        view.scrollLeft = 100;
        fit.click();
        return initial > 0 && Math.abs(width() - initial) < 1 && view.scrollLeft === 0;
    })()`);
    await sleep();
    if (!imageZoom || Math.abs(win.webContents.getZoomFactor()-zoomed)>0.001)
        throw new Error("Image zoom, overflow or fit failed, or changed the document zoom");
    await win.webContents.executeJavaScript("document.querySelector('[data-ui=ruler-reset]').click(); document.querySelector('#zoom-reset').click()");
    await sleep();
    if (win.webContents.getZoomFactor() !== 1) throw new Error("Reset zoom failed");
}

async function checkTextEditor() {
    const run = script => win.webContents.executeJavaScript(script);
    const select = "document.querySelector('#buffers textarea:not([hidden])')";
    const waitFor = async (script,message) => {
        for (let attempt=0;attempt<30;attempt++) {
            if (await run(script)) return;
            await new Promise(resolve => setTimeout(resolve,50));
        }
        throw new Error(message);
    };
    const fixture = current.file;
    const before = current.text;
    await run("document.querySelector('#save').click()");
    await waitFor("document.querySelector('#status').textContent==='Сохранено'","Save in the original encoding failed");
    if (!(await fs.readFile(fixture)).equals(encode(before.replace("- [ ]","- [x]"),"utf16be","\r\n"))) {
        throw new Error("Saving the preview edit changed UTF-16 BOM or CRLF");
    }
    await run("document.querySelector('#new').click()");
    await waitFor("document.querySelectorAll('.tab').length===2","New tab did not open");
    await run("(async () => {const e="+select+"; e.focus(); document.execCommand('insertText',false,'b  \\na\\nβ b\\n'); e.setSelectionRange(0,0); })()");
    const menu = Menu.getApplicationMenu().items.find(item => item.label === "Правка").submenu;
    const lines = menu.items.find(item => item.label === "Строки").submenu;
    lines.items.find(item => item.label === "Переместить вниз").click();
    await waitFor(select+".value==='a\\nb  \\nβ b\\n'","Move line command failed");
    await run("document.execCommand('undo')");
    await waitFor(select+".value==='b  \\na\\nβ b\\n'","Undo after moving a line failed");
    await run("document.querySelector('#find').click(); document.querySelector('[data-ui=query]').value='b';"
        + "document.querySelector('[data-ui=find-word]').checked=true; document.querySelector('[data-ui=replacement]').value='x';"
        + "document.querySelector('[data-ui=replace-all]').click(); document.querySelector('#numbers').click()");
    await waitFor(select+".value==='x  \\na\\nβ x\\n' && document.querySelector('[data-ui=gutter] span')?.textContent==='1'","Replace or line numbers failed");
    await run("document.querySelector('.tab button').click()");
    await waitFor(select+".value.includes('# Prism Windows')","First tab lost its contents");
    await run("document.querySelectorAll('.tab')[1].firstChild.click()");
    await waitFor(select+".value==='x  \\na\\nβ x\\n'","Unsaved edits did not survive tab switch");
    await run(select+".focus(); document.execCommand('undo')");
    await waitFor(select+".value==='b  \\na\\nβ b\\n'","Undo history did not survive tab switch");
    const type = async (text,start,end=start) => run("(() => {const e="+select+"; e.focus(); e.select();"
        +"document.execCommand('insertText',false,"+JSON.stringify(text)+"); e.setSelectionRange("+start+","+end+");})()");
    await type("a\nb",2);
    lines.items.find(item => item.label === "Удалить").click();
    await waitFor(select+".value==='a\\n'","Deleting the last line dropped the previous newline");
    await run("document.execCommand('undo')");
    await waitFor(select+".value==='a\\nb'","Final-line delete was not undoable");
    await type("aa\nbb\ncc",1,5);
    lines.items.find(item => item.label === "Объединить").click();
    await waitFor(select+".value==='aa bb\\ncc'","Joining ignored selection boundaries");
    await type("2\n10\n",0);
    lines.items.find(item => item.label === "Сортировать по возрастанию").click();
    await waitFor(select+".value==='10\\n2\\n'","Plain sort used numeric order or changed final newline");
    lines.items.find(item => item.label === "Сортировать целые числа").click();
    await waitFor(select+".value==='2\\n10\\n'","Explicit numeric sort failed");
    const geometry="ab\nx\n\tZ\n👩‍💻\ne\u0301";
    await type(geometry,2);
    await run("document.querySelector('#column-editor').click(); document.querySelector('dialog [name=literal]').value='!';"
        +"document.querySelector('dialog button[value=text]').click()");
    await waitFor(select+".value==="+JSON.stringify("ab!\nx !\n  !  Z\n👩‍💻 !\ne\u0301 !"),"Column fill did not respect tabs or graphemes");
    await run("document.execCommand('undo')");
    await waitFor(select+".value==="+JSON.stringify(geometry),"Column fill did not undo as one edit");
    await type("a\nb\nc",0);
    await waitFor(select+".value==='a\\nb\\nc' && "+select+".selectionStart===0 && "+select+".selectionEnd===0",
        "Numeric fill fixture lost textarea focus or selection");
    menu.items.find(item => item.label === "Редактор столбца…").click();
    await waitFor("!!document.querySelector('dialog[open] [name=initial]')","Column editor did not open from the menu");
    const submitNumbers = number => run("(() => {const dialog=document.querySelector('dialog[open]');"
        +"dialog.querySelector('[name=initial]').value="+JSON.stringify(number)+";"
        +"const form=dialog.querySelector('form'), button=dialog.querySelector('button[value=numbers]');"
        +"form.requestSubmit(button); return {message:dialog.querySelector('[role=alert]').textContent,"
        +"text:document.querySelector('#buffers textarea:not([hidden])').value,open:dialog.open};})()");
    const overflow = await submitNumbers("9223372036854775807");
    if (!overflow?.open || overflow.text!=="a\nb\nc" || !overflow.message.includes("64-битных")) {
        throw new Error("Column overflow must leave the entire buffer unchanged: "+JSON.stringify(overflow));
    }
    await submitNumbers("9007199254740991");
    await waitFor(select+".value==='9007199254740991a\\n9007199254740992b\\n9007199254740993c'","Column number sequence lost 64-bit precision");
    await run("document.execCommand('undo')");
    await waitFor(select+".value==='a\\nb\\nc'","Numeric fill did not undo as one edit");

}

async function checkWorkspaceSplit() {
    const run = script => win.webContents.executeJavaScript(script);
    const wait = async (probe,message) => {
        for (let attempt=0;attempt<65;attempt++) {
            if (await run(probe)) return;
            await new Promise(resolve=>setTimeout(resolve,75));
        }
        throw new Error(message);
    };
    const left = "document.querySelector('.left-buffer[data-active=true]')";
    const right = "document.querySelector('.right-buffer[data-active=true]')";
    await run("document.querySelector('#left-group .tab button').click()");
    await wait(left+"?.value.includes('# Prism Windows')","Could not select the original left tab");
    await run("document.querySelector('[data-view=stack]').click(); document.querySelector('#workspace-split').click()");
    await wait(right+"?.value==='' && "+left+"?.value.includes('# Prism Windows')","Split duplicated or replaced the left file");
    await wait("document.querySelector('#left-group .document-panes').dataset.view==='stack'","Opened Split changed the left document view");
    const dir = await fs.mkdtemp(path.join(documents.get(selected[0]).root,"right-"));
    const name = path.join(dir,"right.md");
    await fs.writeFile(name,["# Right workspace","","- [ ] Right only","","![different local image](dot.png)","",
        "\x60\x60\x60plantuml","!include include.puml","\x60\x60\x60"].join("\n"));
    await fs.writeFile(path.join(dir,"include.puml"),"Alice -> Bob: Right only include\n");
    const leftImage=await fs.readFile(path.join(documents.get(selected[0]).root,"dot.png"));
    const imageBytes=Buffer.concat([leftImage,Buffer.from("Right fixture")]);
    await fs.writeFile(path.join(dir,"dot.png"),imageBytes);
    const show = dialog.showOpenDialog;
    dialog.showOpenDialog = async () => ({canceled:false,filePaths:[name]});
    try {
        await run("document.querySelector('#open').click()");
        await wait(right+"?.value.startsWith('# Right workspace')","Open did not select a different right-hand file");
    } finally { dialog.showOpenDialog = show; }
    const model = documents.get(selected[1]);
    const img = await session.defaultSession.fetch("rw-image://document/?view="+model.revision+"&path=dot.png");
    if (!img.ok || !Buffer.from(await img.arrayBuffer()).equals(imageBytes)) throw new Error("Right image path used the wrong folder");
    await run("document.querySelector('[data-view=reading]').click()");
    await wait("document.querySelector('#right-group .document-panes').dataset.view==='reading' && document.querySelector('#left-group .document-panes').dataset.view==='stack'",
        "Could not set independent reading modes");
    let headings=[];
    for (let i=0;i<50;i++) {
        const frames=win.webContents.mainFrame.frames.filter(frame=>frame.url===previewURL);
        headings=await Promise.all(frames.map(frame=>frame.executeJavaScript("document.querySelector('h1')?.textContent")));
        if (headings.includes("Prism Windows") && headings.includes("Right workspace")) break;
        await new Promise(resolve=>setTimeout(resolve,100));
    }
    if (!headings.includes("Prism Windows") || !headings.includes("Right workspace")) {
        throw new Error("Independent previews did not render both files: "+JSON.stringify(headings));
    }
    let rightFrame;
    for (const candidate of win.webContents.mainFrame.frames.filter(frame=>frame.url===previewURL)) {
        if (await candidate.executeJavaScript("document.querySelector('h1')?.textContent")==="Right workspace") rightFrame=candidate;
    }
    const beforeTask=await run(left+".value");
    await run(left+".focus()");
    let diagram=false;
    for (let i=0;i<80;i++) {
        diagram=await rightFrame.executeJavaScript("(() => {const uri=document.querySelector('[data-diagram=plantuml] img')?.src;"
            +"return !!uri && atob(uri.split(',')[1]).includes('Right only include');})()");
        if (diagram) break;
        await new Promise(resolve=>setTimeout(resolve,125));
    }
    if (!diagram) throw new Error("Unfocused right preview lost its local PlantUML include");
    await rightFrame.executeJavaScript("document.querySelector('input[data-task-line]').click()");
    await wait(right+".value.includes('- [x] Right only')","Changing a task in the unfocused pane did not update its own document");
    if (await run(left+".value")!==beforeTask) throw new Error("Right task changed the left document");
    await run("document.querySelector('#right-group .tab button').focus()");
    await run("document.querySelector('#workspace-divider').dispatchEvent(new KeyboardEvent('keydown',{key:'ArrowRight',shiftKey:true}))");
    await wait("document.querySelector('#left-group').getBoundingClientRect().width > document.querySelector('#right-group').getBoundingClientRect().width",
        "Divider did not resize the workspace");
    await run("document.querySelector('[data-view=source]').click(); "+right+".focus(); "+right+".setSelectionRange(0,0); document.execCommand('insertText',false,'unsaved ');"
        +"document.querySelector('#workspace-move').click()");
    await wait(left+"?.value.startsWith('unsaved # Right workspace') && document.querySelector('#right-group').hidden",
        "Move did not preserve the edited file or close the empty group");
    await run(left+".focus(); document.execCommand('undo')");
    await wait(left+"?.value.startsWith('# Right workspace')","Undo did not survive moving between groups");
    await wait("document.querySelectorAll('#left-group .tab').length===3","Moving lost an open tab");
}

async function runSmoke(report) {
    if (!report) throw new Error("Missing PRISM_SMOKE_REPORT");
    const until = Date.now() + 45000;
    let counts;
    while (Date.now() < until) {
        const frame = win.webContents.mainFrame.frames.find(item => item.url === previewURL);
        if (frame) {
            counts = await frame.executeJavaScript(
                "({head:document.querySelector('h1')?.textContent,math:!!document.querySelector('.katex')," +
                "table:!!document.querySelector('.column-resize')&&!!document.querySelector('.row-resize')," +
                "task:!!document.querySelector('input[data-task-line]'),mermaid:!!document.querySelector('[data-diagram=mermaid] img')," +
                "uml:!!document.querySelector('[data-diagram=plantuml] img'),image:[...document.querySelectorAll('img')].some(i=>i.src.startsWith('rw-image:') && i.naturalWidth>0)," +
                "error:document.querySelector('.diagram-error')?.textContent})");
            if (counts?.error) throw new Error(JSON.stringify(counts));
            if (counts?.head === "Prism Windows" && counts.math && counts.table && counts.task && counts.mermaid && counts.uml && counts.image) {
                await frame.executeJavaScript("document.querySelector('input[data-task-line]').click()");
                let changed = false;
                for (let attempt = 0; attempt < 20; attempt++) {
                    const value = await win.webContents.executeJavaScript("document.querySelector('#buffers textarea[data-active=true]').value");
                    if (value.includes("- [x]")) { changed = true; break; }
                    await new Promise(resolve => setTimeout(resolve, 50));
                }
                if (!changed) throw new Error("Preview task did not update the source");
                await checkReadingControls(frame);
                await checkTextEditor();
                await checkWorkspaceSplit();
                await fs.writeFile(report, "PASS Windows preview: bundled math, Mermaid and Java/PlantUML, local include and image, table handles, task bridge, Ctrl+wheel and reading rulers, PlantUML and image zoom width/scroll/reset, tabs, search and replace, line numbers and editing with Undo, UTF-16 BOM and CRLF save, two workspace groups and split move with Undo, line/column parity\n");
                return;
            }
        }
        await new Promise(resolve => setTimeout(resolve, 200));
    }
    throw new Error("Preview smoke timed out: " + JSON.stringify(counts));
}

app.whenReady().then(async () => {
    await installProtocols();
    installIPC();
    // Only the two application origins, local image handler, and data images are usable.
    session.defaultSession.webRequest.onBeforeRequest((details, callback) => {
        callback({cancel: !/^(?:prism:\/\/(?:editor|preview)\/|rw-image:\/\/document\/|data:)/i.test(details.url)});
    });
    session.defaultSession.setPermissionRequestHandler((_contents, _permission, callback) => callback(false));
    session.defaultSession.setPermissionCheckHandler(() => false);
    let temp;
    const report = process.env.PRISM_SMOKE_REPORT;
    let outcome = 0;
    try {
        if (smoke) {
            temp = await fs.mkdtemp(path.join(os.tmpdir(), "prism-windows-check-"));
            await fs.writeFile(path.join(temp, "include.puml"), "Alice -> Bob: Local include\n");
            await fs.writeFile(path.join(temp, "dot.png"), Buffer.from("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGOQNFUCAADbAHHQzi48AAAAAElFTkSuQmCC", "base64"));
            await fs.writeFile(path.join(temp, "wide.svg"), '<svg xmlns="http://www.w3.org/2000/svg" width="1600" height="100" viewBox="0 0 1600 100"><rect width="1600" height="100" fill="gray"/></svg>');
            const name = path.join(temp, "prism.md");
            await fs.writeFile(name, encode([
                "# Prism Windows","", "- [ ] Example", "", "$x^2$", "", "| A | B |","| --- | --- |","| 1 | 2 |","", "![dot](dot.png)","", "![wide image](wide.svg)","",
                "\x60\x60\x60mermaid","flowchart TD","A --> B","\x60\x60\x60","",
                "\x60\x60\x60plantuml","!include include.puml","\x60\x60\x60"
            ].join("\n"),"utf16be","\r\n"));
            add(await fromDisk(name));
        } else {
            const paths = process.argv.slice(app.isPackaged ? 1 : 2).filter(item=>!item.startsWith("-") &&
                [...markdownExtensions,"txt"].includes(path.extname(item).slice(1).toLowerCase()));
            startupError = await openPaths(paths,0) || undefined;
        }
        if (!current) blank();
        win = new BrowserWindow({width:1160,height:755,minWidth:690,minHeight:430,show:false,title:"Prism",
            webPreferences:{preload:path.join(__dirname,"preload.cjs"),nodeIntegration:false,contextIsolation:true,sandbox:true}});
        win.webContents.setWindowOpenHandler(() => ({action:"deny"}));
        win.webContents.on("will-frame-navigate", (event, url) => {
            const target = typeof url === "string" ? url : event.url;
            if (target !== editorURL && target !== previewURL) event.preventDefault();
        });
        win.on("close", event => {
            if (quitConfirmed) return;
            event.preventDefault();
            fileAction(async () => {
                if (!await confirmHexClose()) return;
                const tabs = await liveDirty();
                if (tabs.length) {
                    const choice = await closeChoice();
                    if (choice === 0) {
                        const result = await saveBatch(await liveDirty());
                        if (result.warning || (await liveDirty()).length) {
                            win.webContents.send("prism:notice", batchMessage(result)+" Вкладки оставлены открытыми.",state());
                            return;
                        }
                    } else if (choice !== 1) return;
                }
                quitConfirmed = true;
                win.close();
            }).catch(error=>{
                if (hex) win.webContents.send("prism:hex-error",error.message);
                else win.webContents.send("prism:notice",error.message);
            });
        });
        installMenu();
        await win.loadURL(editorURL);
        if (smoke) await runSmoke(report);
        else win.show();
    } catch (error) {
        if (smoke && report) await fs.writeFile(report, String(error.stack || error)).catch(() => {});
        console.error(error);
        outcome = 1;
    } finally { if (temp) await fs.rm(temp,{force:true,recursive:true}).catch(() => {}); }
    if (smoke || outcome) app.exit(outcome);
}).catch(error => { console.error(error); app.exit(1); });

app.on("window-all-closed", () => app.quit());
