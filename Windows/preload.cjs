"use strict";
const {contextBridge, ipcRenderer} = require("electron");
contextBridge.exposeInMainWorld("prism", {
    initial: () => ipcRenderer.invoke("prism:initial"),
    open: format => ipcRenderer.invoke("prism:open", format),
    save: (id, text, as, format) => ipcRenderer.invoke("prism:save", id, text, as, format),
    create: () => ipcRenderer.invoke("prism:new"),
    activate: id => ipcRenderer.invoke("prism:activate", id),
    close: id => ipcRenderer.invoke("prism:close", id),
    zoom: value => ipcRenderer.invoke("prism:zoom", value),
    dirty: (id, value) => ipcRenderer.send("prism:dirty", id, value),
    plantuml: (source, revision) => ipcRenderer.invoke("prism:plantuml", source, revision),
    onCommand: handler => ipcRenderer.on("prism:command", (_event, command) => handler(command))
});
