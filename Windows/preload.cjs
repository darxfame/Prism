"use strict";
const {contextBridge, ipcRenderer} = require("electron");
contextBridge.exposeInMainWorld("prism", {
    initial: () => ipcRenderer.invoke("prism:initial"),
    open: () => ipcRenderer.invoke("prism:open"),
    save: (text, as) => ipcRenderer.invoke("prism:save", text, as),
    zoom: value => ipcRenderer.invoke("prism:zoom", value),
    dirty: value => ipcRenderer.send("prism:dirty", value),
    plantuml: (source, revision) => ipcRenderer.invoke("prism:plantuml", source, revision),
    onCommand: handler => ipcRenderer.on("prism:command", (_event, command) => handler(command))
});
