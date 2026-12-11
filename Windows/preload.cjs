"use strict";
const {contextBridge, ipcRenderer} = require("electron");
contextBridge.exposeInMainWorld("prism", {
    initial: () => ipcRenderer.invoke("prism:initial"),
    hex: (action,options) => ipcRenderer.invoke("prism:hex", action, options),
    onHexError: handler => ipcRenderer.on("prism:hex-error", (_event,message) => handler(message)),
    open: (group,format) => ipcRenderer.invoke("prism:open", group, format),
    save: (id, text, as, format) => ipcRenderer.invoke("prism:save", id, text, as, format),
    search: (...args) => ipcRenderer.invoke("prism:workspace-search", ...args),
    replacementDetails: (id,index,page) => ipcRenderer.invoke("prism:workspace-replacement-details",id,index,page),
    replaceWorkspace: (id,indices) => ipcRenderer.invoke("prism:workspace-replace",id,indices),
    projects: () => ipcRenderer.invoke("prism:projects"),
    editProject: (action,id,value) => ipcRenderer.invoke("prism:edit-project",action,id,value),
    jump: (generation,index) => ipcRenderer.invoke("prism:workspace-jump", generation,index),
    textClipboard: text => ipcRenderer.invoke("prism:text-clipboard", text),
    saveAll: () => ipcRenderer.invoke("prism:saveAll"),
    reopen: () => ipcRenderer.invoke("prism:reopen"),
    create: group => ipcRenderer.invoke("prism:new", group),
    split: () => ipcRenderer.invoke("prism:split"),
    move: id => ipcRenderer.invoke("prism:move", id),
    activate: id => ipcRenderer.invoke("prism:activate", id),
    close: id => ipcRenderer.invoke("prism:close", id),
    zoom: value => ipcRenderer.invoke("prism:zoom", value),
    dirty: (id, value) => ipcRenderer.send("prism:dirty", id, value),
    plantuml: (source, revision) => ipcRenderer.invoke("prism:plantuml", source, revision),
    onSaved: handler => ipcRenderer.on("prism:saved", (_event,id,text) => handler(id,text)),
    onNotice: handler => ipcRenderer.on("prism:notice", (_event,text,state) => handler(text,state)),
    onCommand: handler => ipcRenderer.on("prism:command", (_event, command) => handler(command))
});
