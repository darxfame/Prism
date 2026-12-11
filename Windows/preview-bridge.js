"use strict";
const editorOrigin = "prism://editor";
let revision = 0, request = 0, documentId = 0;
Object.defineProperty(window,"prismPreviewContext",{value:() => ({revision,documentId})});
let tableSizes=new Map();
Object.defineProperty(window,"prismTableDimensions",{value:()=>{
    const context={revision,documentId};
    return {sizes:tableSizes,save:(key,value)=>parent.postMessage({kind:"tableDimensions",key,value,...context},editorOrigin)};
}});
const pending = new Map();
// Keep the API shared with the macOS WebKit preview without giving this frame native IPC.
Object.defineProperty(window, "webkit", {value:{messageHandlers:{
    sourceLine:{postMessage: value => parent.postMessage({kind:"sourceLine",value,revision},editorOrigin)},
    toggleTask:{postMessage: value => parent.postMessage({kind:"toggleTask",value,revision},editorOrigin)},
    plantuml:{postMessage: source => new Promise(resolve => {
        const id = ++request;
        const timer = setTimeout(() => {
            pending.delete(id);
            resolve({error:"PlantUML не ответил вовремя."});
        }, 25000);
        pending.set(id, {resolve,timer});
        parent.postMessage({kind:"plantuml",source,id,revision},editorOrigin);
    })}
}}});

window.addEventListener("message", event => {
    if (event.source !== parent || event.origin !== editorOrigin || !event.data) return;
    const message = event.data;
    if (message.kind === "render") {
        if (revision!==message.revision || documentId!==message.documentId) lastText=undefined;
        if (message.text!==lastText) tableSizes=new Map(message.tableSizes);
        revision = message.revision;
        if (documentId !== message.documentId) window.scrollTo(0,0);
        documentId = message.documentId;
        updatePreview(message.text, true, message.anchor);
        if (message.outline) parent.postMessage({kind:"outline",items:headingsIn(message.text),revision},editorOrigin);
    } else if (message.kind === "pageScale") {
        setPreviewPageScale(message.value);
    } else if (message.kind === "layout") {
        const {left,right,alignment,indent} = message.settings || {};
        const style = document.documentElement.style;
        for (const [name, value] of [["left",left],["right",right]]) {
            if (Number.isFinite(value) && value >= 0 && value <= 100) style.setProperty("--reading-" + name, value + "%");
            else style.removeProperty("--reading-" + name);
        }
        if (["left","center","right","justify"].includes(alignment)) style.setProperty("--reading-alignment",alignment);
        if (Number.isFinite(indent) && indent >= -80 && indent <= 100) {
            style.setProperty("--reading-paragraph-indent", indent + "px");
            style.setProperty("--reading-paragraph-padding", Math.max(0,-indent) + "px");
        }
        if (currentAnchor) alignPreview(currentAnchor);
    } else if (message.kind === "jump") {
        jumpToLine(message.line);
    } else if (message.kind === "diagramResult") {
        const job = pending.get(message.id);
        if (!job) return;
        pending.delete(message.id);
        clearTimeout(job.timer);
        job.resolve(message.result);
    }
});
window.addEventListener("DOMContentLoaded", () => {
    parent.postMessage({kind:"ready"},editorOrigin);
    document.addEventListener("pointerdown",() => parent.postMessage({kind:"focus"},editorOrigin));
    document.addEventListener("click", event => {
        const link = event.target.closest("a");
        if (link && !link.getAttribute("href")?.startsWith("#")) event.preventDefault();
    });
});

window.addEventListener("wheel", event => {
    if (!event.ctrlKey || !event.deltaY) return;
    event.preventDefault();
    parent.postMessage({kind:"zoomWheel",delta:Math.sign(event.deltaY)},editorOrigin);
}, {passive:false});
