"use strict";

const hexDialog=document.getElementById("hex-editor");
const hexForm=hexDialog.querySelector("form"), hexFields=hexForm.elements;
const hexMessage=hexDialog.querySelector("output");
const hexRows=document.getElementById("hex-rows");
let hexState, hexBusy=false;

const hexNumber = offset => offset.toString(16).toUpperCase();
function hexOffset() {
    const value=hexFields.offset.value.trim();
    if (!/^(?:0x)?[0-9a-f]{1,8}$/i.test(value)) throw new Error("Введите смещение HEX, например 0x10.");
    return parseInt(value,16);
}

function showHex(select,count=1) {
    const {file,length,start,bytes,dirty,undo,redo}=hexState;
    const width=Number(hexFields.width.value);
    let selection=select;
    if (selection===undefined) {
        try { selection=hexOffset(); } catch { selection=start; }
    }
    const lengthSelected=select===undefined ? Number(hexFields.count.value) : count;
    if (select!==undefined) {
        hexFields.offset.value=hexNumber(selection);
        hexFields.count.value=lengthSelected;
    }
    const label=document.getElementById("hex-file");
    label.textContent=file.split(/[\\/]/).at(-1)+(dirty?" •":"");
    label.title=file;
    document.getElementById("hex-summary").textContent=length.toLocaleString("ru-RU")+" байт · "+
        (length ? "0x"+hexNumber(start)+"–0x"+hexNumber(start+bytes.length-1) : "Пустой файл");
    const rows=[];
    for (let begin=0;begin<bytes.length;begin+=width) {
        const row=document.createElement("tr"), address=document.createElement("th");
        address.scope="row";
        address.textContent=hexNumber(start+begin).padStart(8,"0");
        const values=document.createElement("td"), ascii=document.createElement("td");
        values.className="hex-byte-row";
        for (let n=begin;n<begin+width;n++) {
            if (n>=bytes.length) {
                const gap=document.createElement("span");
                gap.textContent="  ";
                values.append(gap);
                continue;
            }
            const byte=bytes[n], position=start+n;
            const button=document.createElement("button"), symbol=document.createElement("span");
            const selected=position>=selection && position<selection+lengthSelected;
            button.type="button";
            button.textContent=hexNumber(byte).padStart(2,"0");
            button.title="0x"+hexNumber(position);
            button.setAttribute("aria-label",button.title+": "+button.textContent);
            button.setAttribute("aria-pressed",String(selected));
            button.dataset.hexOffset=position;
            symbol.textContent=byte>=32 && byte<=126 ? String.fromCharCode(byte) : ".";
            symbol.dataset.selected=String(selected);
            ascii.append(symbol);
            values.append(button);
        }
        row.append(address,values,ascii);
        rows.push(row);
    }
    hexRows.replaceChildren(...rows);
    hexForm.querySelector('[data-hex="previous"]').disabled=start===0;
    hexForm.querySelector('[data-hex="next"]').disabled=start+bytes.length>=length;
    hexForm.querySelector('[data-hex="undo"]').disabled=!undo;
    hexForm.querySelector('[data-hex="redo"]').disabled=!redo;
    hexForm.querySelector('[data-hex="save"]').disabled=!dirty;
}

async function runHex(action,view) {
    if (hexBusy) return;
    if (action!=="open" && !hexDialog.open) return;
    hexBusy=true;
    hexForm.inert=true;
    hexDialog.setAttribute("aria-busy","true");
    if (action==="open") hexFields.width.value="16";
    try {
        const width=Number(hexFields.width.value);
        const start=["edit","find","copy"].includes(action) ? hexOffset() : 0;
        const count=Number(hexFields.count.value);
        if (["edit","copy"].includes(action) && !/^\d+$/.test(hexFields.count.value)) {
            throw new Error("Введите длину диапазона в байтах.");
        }
        const text=action==="find" ? hexFields.findBytes.value : hexFields.patch.value;
        const result=await window.prism.hex(action,{width,start,count,text,view:view ?? hexState?.start ?? 0});
        if (!result) return;
        if (result.error) throw new Error(result.error);
        hexMessage.textContent="";
        if (result.closed) { hexState=undefined; hexDialog.close(); return; }
        if (result.notFound) { hexMessage.textContent="Байты не найдены."; return; }
        if (result.copied) {hexMessage.textContent="HEX скопирован."; return;}
        hexState=result;
        if (action==="open") {
            hexFields.patch.value=hexFields.findBytes.value="";
            hexDialog.showModal();
            showHex(0,result.length ? 1 : 0);
        } else {
            // Browsing another page moves the range to that page; width changes retain the selected byte.
            const next=result.selected ?? view ?? (action==="edit" ? start : undefined);
            if (action==="edit") hexFields.patch.value="";
            showHex(next===undefined ? undefined : Math.min(next,result.length),
                result.count ?? (next!==undefined && next<result.length ? 1 : 0));
        }
        if (action==="save" || action==="saveAs") hexMessage.textContent="Сохранено.";
    } catch (error) {
        if (hexDialog.open) hexMessage.textContent=error.message;
        else document.getElementById("status").textContent=error.message;
    } finally {hexForm.inert=false; hexBusy=false; hexDialog.setAttribute("aria-busy","false");}
}

function hexGo() {
    if (hexBusy) return;
    try {
        const offset=hexOffset();
        if (offset>hexState.length) throw new Error("Смещение выходит за пределы файла.");
        runHex("page",offset);
    } catch (error) { hexMessage.textContent=error.message; }
}
hexForm.addEventListener("submit",event=>event.preventDefault());
for (const button of hexForm.querySelectorAll("[data-hex]")) {
    button.addEventListener("click",()=>{
        if (hexBusy) return;
        const action=button.dataset.hex;
        if (action==="go") hexGo();
        else if (action==="previous" || action==="next") {
            const delta=16*Number(hexFields.width.value)*(action==="next" ? 1 : -1);
            runHex("page",Math.max(0,hexState.start+delta));
        } else runHex(action);
    });
}
hexRows.addEventListener("click",event=>{
    if (hexBusy) return;
    const button=event.target.closest("[data-hex-offset]");
    if (!button) return;
    const offset=Number(button.dataset.hexOffset);
    let anchor=offset;
    if (event.shiftKey) {
        try { anchor=hexOffset(); } catch { anchor=offset; }
    }
    showHex(Math.min(anchor,offset),Math.abs(anchor-offset)+1);
    hexRows.querySelector('[data-hex-offset="'+offset+'"]')?.focus();
});
hexFields.width.addEventListener("change",()=>{try {runHex("page",hexOffset());} catch {runHex("page");}});
hexFields.offset.addEventListener("keydown",event=>{if (event.key==="Enter" && !event.isComposing) {event.preventDefault(); hexGo();}});
hexFields.findBytes.addEventListener("keydown",event=>{if (event.key==="Enter" && !event.isComposing) {event.preventDefault(); runHex("find");}});
hexDialog.addEventListener("cancel",event=>{event.preventDefault(); runHex("close");});
window.prism.onHexError(message=>{if (hexDialog.open) hexMessage.textContent=message;});
