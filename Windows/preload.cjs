"use strict";
const {contextBridge, ipcRenderer} = require("electron");
contextBridge.exposeInMainWorld("prism", {
    initial: () => ipcRenderer.invoke("prism:initial"),
    open: (group,format) => ipcRenderer.invoke("prism:open", group, format),
    save: (id, text, as, format) => ipcRenderer.invoke("prism:save", id, text, as, format),
    create: group => ipcRenderer.invoke("prism:new", group),
    split: () => ipcRenderer.invoke("prism:split"),
    move: id => ipcRenderer.invoke("prism:move", id),
    activate: id => ipcRenderer.invoke("prism:activate", id),
    close: id => ipcRenderer.invoke("prism:close", id),
    zoom: value => ipcRenderer.invoke("prism:zoom", value),
    dirty: (id, value) => ipcRenderer.send("prism:dirty", id, value),
    plantuml: (source, revision) => ipcRenderer.invoke("prism:plantuml", source, revision),
    onCommand: handler => ipcRenderer.on("prism:command", (_event, command) => handler(command))
});
