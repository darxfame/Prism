"use strict";

const { app, BrowserWindow, Menu, dialog, ipcMain, protocol, session } = require("electron");
const fs = require("node:fs/promises");
const path = require("node:path");
const os = require("node:os");
const { readFile, resolveLocal, decode, replaceFile, diagram, textLimit } = require("./files.cjs");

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

const editorAssets = new Set(["index.html","editor.js","editor.css","layout.js"]);
const types = {".html":"text/html; charset=utf-8", ".js":"text/javascript; charset=utf-8", ".css":"text/css; charset=utf-8",
    ".woff2":"font/woff2", ".png":"image/png", ".jpg":"image/jpeg", ".jpeg":"image/jpeg", ".gif":"image/gif",
    ".webp":"image/webp", ".svg":"image/svg+xml", ".bmp":"image/bmp"};
const imageExtensions = new Set([".png",".jpg",".jpeg",".gif",".webp",".svg",".bmp"]);
const filters = [{name:"Markdown и текст", extensions:["md","markdown","txt","mdown"]}, {name:"Все файлы", extensions:["*"]}];
let win, current, dirty = false, revision = 0, busy = false, quitConfirmed = false, startupError;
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
            const file = await resolveLocal(current?.root, uri.searchParams.get("path"));
            const ext = path.extname(file).toLowerCase();
            return imageExtensions.has(ext) ? respond(await readFile(file, 8 * 1024 * 1024), types[ext]) : missing();
        } catch { return missing(); }
    });
}

async function fromDisk(file) {
    const real = await fs.realpath(file);
    const original = await readFile(real, textLimit);
    const decoded = decode(original);
    return {...decoded, file:real, root:path.dirname(real), original, revision:++revision};
}

function state() {
    return {text:current?.text || "", name:current ? path.basename(current.file) : "Без названия",
        revision:current?.revision || 0, error:startupError};
}

async function confirmDiscard() {
    if (!dirty) return true;
    const {response} = await dialog.showMessageBox(win, {type:"warning", message:"Есть несохранённые правки.",
        buttons:["Отмена","Не сохранять"],defaultId:0,cancelId:0,noLink:true});
    return response === 1;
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

function installIPC() {
    handle("initial", state);
    handle("zoom", value => {
        if (typeof value !== "number" || !Number.isFinite(value) || value < 0.7 || value > 2.5) {
            throw new Error("Масштаб должен быть от 70 до 250 %.");
        }
        win.webContents.setZoomFactor(value);
        return win.webContents.getZoomFactor();
    });
    handle("open", () => fileAction(async () => {
        if (!await confirmDiscard()) return null;
        const {canceled,filePaths} = await dialog.showOpenDialog(win, {filters,properties:["openFile"]});
        if (canceled) return null;
        current = await fromDisk(filePaths[0]); dirty = false; startupError = undefined;
        return state();
    }));
    handle("save", (text, as) => fileAction(async () => {
        if (typeof text !== "string" || Buffer.byteLength(text) > textLimit || /\0|\r/.test(text)) throw new Error("Недопустимый текст.");
        let file = current?.file;
        if (!file || as === true) {
            const result = await dialog.showSaveDialog(win, {filters,defaultPath:file || "Без названия.md"});
            if (result.canceled) return null;
            file = result.filePath;
        }
        const target = path.join(await fs.realpath(path.dirname(file)), path.basename(file));
        const same = current?.file && path.relative(current.file, target) === "";
        if (same && current.eol === null && text !== current.text) {
            throw new Error("Смешанные окончания строк. Сохраните копию через «Сохранить как…».");
        }
        const eol = current?.eol || "\n";
        // Capture the exact on-disk bytes for both overwrite paths.
        const expected = same ? current.original : await readFile(target, textLimit).catch(error => {
            if (error.code === "ENOENT") return null;
            throw error;
        });
        const bytes = same && text === current.text ? current.original
            : Buffer.from((current?.bom ? "\uFEFF" : "") + text.replaceAll("\n", eol));
        if (bytes.length > textLimit) throw new Error("Размер файла превышает 4 МБ.");
        await replaceFile(target, bytes, expected);
        current = await fromDisk(target);
        return state();
    }));
    ipcMain.on("prism:dirty", (event, value) => { if (trusted(event) && typeof value === "boolean") dirty = value; });
    handle("plantuml", (source, requested) => {
        if (requested !== (current?.revision || 0) || pendingDiagrams >= 12) return {error:"Предпросмотр обновляется."};
        const root = current?.root;
        pendingDiagrams++;
        const work = diagramWork.then(async () => {
            if (requested !== (current?.revision || 0)) throw new Error("Документ изменился.");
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
            {label:"Открыть…", accelerator:"CmdOrCtrl+O", click:command("open")},
            {label:"Сохранить", accelerator:"CmdOrCtrl+S", click:command("save")},
            {label:"Сохранить как…", accelerator:"CmdOrCtrl+Shift+S", click:command("saveAs")},
            {type:"separator"}, {role:"quit", label:"Выйти"}
        ]},
        {label:"Правка", submenu:[{role:"undo", label:"Отменить"},{role:"redo",label:"Повторить"},
            {type:"separator"},{role:"cut",label:"Вырезать"},{role:"copy",label:"Копировать"},
            {role:"paste",label:"Вставить"},{role:"selectAll",label:"Выделить всё"}]},
        {label:"Вид", submenu:[
            {label:"Увеличить",accelerator:"CmdOrCtrl+Plus",click:command("zoomIn")},
            {label:"Уменьшить",accelerator:"CmdOrCtrl+-",click:command("zoomOut")},
            {label:"Масштаб 100 %",accelerator:"CmdOrCtrl+0",click:command("zoomReset")},
            {type:"separator"}, {label:"Линейки чтения",accelerator:"CmdOrCtrl+Shift+U",click:command("rulers")}
        ]}
    ]));
}

async function checkReadingControls(frame) {
    const sleep = () => new Promise(resolve => setTimeout(resolve,110));
    const zoomLabel = () => win.webContents.executeJavaScript("document.querySelector('#zoom-reset').textContent");
    const start = win.webContents.getZoomFactor();
    const before = await zoomLabel();
    await win.webContents.executeJavaScript("document.querySelector('textarea').dispatchEvent(new WheelEvent('wheel',{deltaY:-120,ctrlKey:true,bubbles:true,cancelable:true}))");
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
        "document.querySelector('#ruler-left').dispatchEvent(new KeyboardEvent('keydown',{key:'ArrowRight',shiftKey:true}));" +
        "document.querySelector('#ruler-height').dispatchEvent(new KeyboardEvent('keydown',{key:'ArrowUp',shiftKey:true}));");
    await sleep();
    const margins = await frame.executeJavaScript("document.documentElement.style.getPropertyValue('--reading-left')");
    const height = await win.webContents.executeJavaScript("document.querySelector('#preview-surface').style.getPropertyValue('--reading-height')");
    if (!margins.endsWith('%') || height !== "95%") throw new Error("Reading rulers did not reach preview");
    await win.webContents.executeJavaScript("document.querySelector('#ruler-reset').click(); document.querySelector('#zoom-reset').click()");
    await sleep();
    if (win.webContents.getZoomFactor() !== 1) throw new Error("Reset zoom failed");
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
                    const value = await win.webContents.executeJavaScript("document.querySelector('textarea').value");
                    if (value.includes("- [x]")) { changed = true; break; }
                    await new Promise(resolve => setTimeout(resolve, 50));
                }
                if (!changed) throw new Error("Preview task did not update the source");
                await checkReadingControls(frame);
                await fs.writeFile(report, "PASS Windows preview: bundled math, Mermaid and Java/PlantUML, local include and image, table handles, task bridge, Ctrl+wheel and reading rulers\n");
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
            const name = path.join(temp, "prism.md");
            await fs.writeFile(name, [
                "# Prism Windows","", "- [ ] Example", "", "$x^2$", "", "| A | B |","| --- | --- |","| 1 | 2 |","", "![dot](dot.png)","",
                "\x60\x60\x60mermaid","flowchart TD","A --> B","\x60\x60\x60","",
                "\x60\x60\x60plantuml","!include include.puml","\x60\x60\x60"
            ].join("\n"));
            current = await fromDisk(name);
        } else {
            const arg = process.argv.slice(app.isPackaged ? 1 : 2).find(item => !item.startsWith("-") && /\.(?:md|markdown|mdown|txt)$/i.test(item));
            if (arg) {
                try { current = await fromDisk(path.resolve(arg)); }
                catch (error) { startupError = error.message; }
            }
        }
        win = new BrowserWindow({width:1160,height:755,minWidth:690,minHeight:430,show:false,title:"Prism",
            webPreferences:{preload:path.join(__dirname,"preload.cjs"),nodeIntegration:false,contextIsolation:true,sandbox:true}});
        win.webContents.setWindowOpenHandler(() => ({action:"deny"}));
        win.webContents.on("will-frame-navigate", (event, url) => {
            const target = typeof url === "string" ? url : event.url;
            if (target !== editorURL && target !== previewURL) event.preventDefault();
        });
        win.on("close", event => {
            if (!dirty || quitConfirmed) return;
            event.preventDefault();
            if (busy) return;
            busy = true;
            confirmDiscard().then(ok => { if (ok) { quitConfirmed = true; win.close(); } }).finally(() => { busy = false; });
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
