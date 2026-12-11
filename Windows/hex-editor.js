"use strict";

const hexDialog=document.getElementById("hex-editor");
const hexForm=hexDialog.querySelector("form"), hexFields=hexForm.elements;
const hexMessage=hexDialog.querySelector("output");
const hexRows=document.getElementById("hex-rows");
const hexEditControls=hexForm.querySelectorAll("[data-hex-edit]");
const hexDiffControls=hexForm.querySelectorAll("[data-hex-diff]");
let hexState, hexAnchor, hexMatch, hexEditView, hexBusy=false;

const hexNumber = offset => offset.toString(16).toUpperCase();
function hexOffset() {
    const value=hexFields.offset.value.trim();
    if (!/^(?:0x)?[0-9a-f]{1,8}$/i.test(value)) throw new Error("Введите смещение HEX, например 0x10.");
    return parseInt(value,16);
}

function showHex(select,count=1) {
    const {file,length,start,bytes,dirty,undo,redo,otherBytes,otherFile,baseLength,otherLength,identical}=hexState;
    const comparing=!!otherBytes, visible=Math.max(bytes.length,otherBytes?.length ?? 0);
    hexDialog.classList.toggle("hex-comparing",comparing);
    for (const control of hexEditControls) control.hidden=comparing;
    for (const control of hexDiffControls) control.hidden=!comparing;
    document.getElementById("hex-base-heading").textContent=comparing ? "A · HEX" : "HEX";
    document.getElementById("hex-ascii-heading").textContent=comparing ? "A · ASCII" : "ASCII";
    const width=Number(hexFields.width.value);
    let selection=select;
    if (selection===undefined) {
        try { selection=hexOffset(); } catch { selection=start; }
    }
    const lengthSelected=comparing ? 1 : select===undefined ? Number(hexFields.count.value) : count;
    if (select!==undefined) {
        hexAnchor=selection;
        hexFields.offset.value=hexNumber(selection);
        hexFields.count.value=lengthSelected;
    }
    const baseName=file.split(/[\\/]/).at(-1);
    const label=document.getElementById("hex-file");
    label.textContent=baseName+(dirty?" •":"");
    const comparison=document.getElementById("hex-comparison");
    if (comparing) {
        const name=otherFile.split(/[\\/]/).at(-1);
        comparison.textContent="A: "+baseName+" ("+baseLength.toLocaleString("ru-RU")+") · B: "+name+
            " ("+otherLength.toLocaleString("ru-RU")+") · "+(identical ? "Байты совпадают" : "По смещениям · Только просмотр");
        comparison.title="B: "+otherFile;
    }
    label.title=file;
    document.getElementById("hex-summary").textContent=length.toLocaleString("ru-RU")+" байт · "+
        (length ? "0x"+hexNumber(start)+"–0x"+hexNumber(start+visible-1) : "Пустой файл");
    const rows=[];
    for (let begin=0;begin<visible;begin+=width) {
        const row=document.createElement("tr"), address=document.createElement("th");
        address.scope="row";
        address.textContent=hexNumber(start+begin).padStart(8,"0");
        row.append(address);
        const appendSide=(side,sideLabel)=>{
            const values=document.createElement("td"), ascii=document.createElement("td");
            values.className="hex-byte-row";
            for (let n=begin;n<begin+width;n++) {
                if (n>=visible) {
                    const gap=document.createElement("span");
                    gap.textContent="  ";
                    values.append(gap);
                    continue;
                }
                const byte=side[n], position=start+n;
                const button=document.createElement("button"), symbol=document.createElement("span");
                const selected=position>=selection && position<selection+lengthSelected;
                const different=comparing && bytes[n]!==otherBytes[n];
                button.type="button";
                button.textContent=byte===undefined ? "--" : hexNumber(byte).padStart(2,"0");
                button.title="0x"+hexNumber(position);
                button.setAttribute("aria-label",sideLabel+button.title+": "+
                    (byte===undefined ? "нет байта" : button.textContent)+(different ? ", отличие" : ""));
                button.setAttribute("aria-pressed",String(selected));
                button.dataset.hexOffset=position;
                if (sideLabel==="B · ") button.dataset.hexSide="b";
                symbol.textContent=byte===undefined ? "–" : byte>=32 && byte<=126 ? String.fromCharCode(byte) : ".";
                symbol.dataset.selected=String(selected);
                if (different) button.dataset.difference=symbol.dataset.difference="true";
                ascii.append(symbol);
                values.append(button);
            }
            row.append(values,ascii);
        };
        appendSide(bytes,comparing ? "A · " : "");
        if (comparing) appendSide(otherBytes,"B · ");
        rows.push(row);
    }
    hexRows.replaceChildren(...rows);
    hexForm.querySelector('[data-hex="previous"]').disabled=start===0;
    hexForm.querySelector('[data-hex="next"]').disabled=start+visible>=length;
    hexForm.querySelector('[data-hex="diffPrevious"]').disabled=!!identical;
    hexForm.querySelector('[data-hex="diffNext"]').disabled=!!identical;
    hexForm.querySelector('[data-hex="undo"]').disabled=!undo;
    hexForm.querySelector('[data-hex="redo"]').disabled=!redo;
    hexForm.querySelector('[data-hex="save"]').disabled=!dirty;
}

async function runHex(action,view,preserveSelection=false) {
    if (hexBusy) return;
    if (action!=="open" && !hexDialog.open) return;
    hexBusy=true;
    hexForm.inert=true;
    hexDialog.setAttribute("aria-busy","true");
    if (action==="open") hexFields.width.value="16";
    let focus;
    try {
        const width=action==="compareEnd" ? hexEditView.width : Number(hexFields.width.value);
        const finding=action==="find" || action==="findNext";
        const start=action==="findNext" && hexMatch!==undefined ? hexMatch+1 :
            (finding || ["edit","copy","diffPrevious","diffNext"].includes(action)) ? hexOffset() : 0;
        const count=Number(hexFields.count.value);
        if (["edit","copy"].includes(action) && !/^\d+$/.test(hexFields.count.value)) {
            throw new Error("Введите длину диапазона в байтах.");
        }
        const text=finding ? hexFields.findBytes.value : hexFields.patch.value;
        const result=await window.prism.hex(finding ? "find" : action,{width,start,count,text,
            view:view ?? (action==="edit" ? start : (action==="compareEnd" ? hexEditView?.view : hexState?.start) ?? 0)});
        if (!result) return;
        if (result.error) throw new Error(result.error);
        hexMessage.textContent="";
        if (result.closed) { hexEditView=hexState=undefined; hexDialog.close(); return; }
        if (result.edge) { hexMessage.textContent="В этом направлении больше нет отличий."; return; }
        if (result.notFound) { hexMessage.textContent="Байты не найдены."; return; }
        if (result.copied) {hexMessage.textContent="HEX скопирован."; return;}
        if (action==="compare") {
            hexEditView={offset:hexFields.offset.value,count:hexFields.count.value,anchor:hexAnchor,view:hexState.start,width};
        }
        hexState=result;
        if (finding) hexMatch=result.selected;
        else if (["open","edit","undo","redo"].includes(action)) hexMatch=undefined;
        if (action==="open") {
            hexFields.patch.value=hexFields.findBytes.value="";
            hexDialog.showModal();
            showHex(0,result.length ? 1 : 0);
        } else if (action==="compareEnd") {
            if (hexEditView) {
                hexFields.offset.value=hexEditView.offset;
                hexFields.count.value=hexEditView.count;
                hexAnchor=hexEditView.anchor;
                hexFields.width.value=width;
                hexEditView=undefined;
            }
            showHex();
            focus='[data-hex="compare"]';
        } else {
            // A width change reflows the viewport without changing the editable range.
            const next=result.selected ?? (preserveSelection ? undefined : view) ?? (action==="edit" ? start : undefined);
            if (action==="edit") hexFields.patch.value="";
            showHex(next===undefined ? undefined : Math.min(next,result.length),
                result.count ?? (next!==undefined && next<result.length ? 1 : 0));
            if (action==="compare") focus='[data-hex="compareEnd"]';
        }
        if (action==="save" || action==="saveAs") hexMessage.textContent="Сохранено.";
    } catch (error) {
        if (hexDialog.open) hexMessage.textContent=error.message;
        else document.getElementById("status").textContent=error.message;
    } finally {
        hexForm.inert=false;
        hexBusy=false;
        hexDialog.setAttribute("aria-busy","false");
        if (focus) hexForm.querySelector(focus).focus();
    }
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
    if (event.shiftKey && !hexState.otherBytes) {
        try { anchor=hexAnchor ?? hexOffset(); } catch { anchor=offset; }
    }
    showHex(Math.min(anchor,offset),Math.abs(anchor-offset)+1);
    hexAnchor=anchor;
    [...hexRows.querySelectorAll('[data-hex-offset="'+offset+'"]')].at(button.dataset.hexSide==="b" ? 1 : 0)?.focus();
});
hexFields.width.addEventListener("change",()=>{
    let view;
    try { view=hexOffset(); } catch { /* Leave an unfinished offset as typed. */ }
    runHex("page",view,true);
});
hexFields.offset.addEventListener("input",()=>{hexAnchor=undefined; if (!hexState?.otherBytes) hexMatch=undefined;});
hexFields.findBytes.addEventListener("input",()=>{hexMatch=undefined;});
hexFields.offset.addEventListener("keydown",event=>{if (event.key==="Enter" && !event.isComposing) {event.preventDefault(); hexGo();}});
hexFields.findBytes.addEventListener("keydown",event=>{if (event.key==="Enter" && !event.isComposing) {event.preventDefault(); runHex("find");}});
hexDialog.addEventListener("cancel",event=>{event.preventDefault(); runHex(hexState?.otherBytes ? "compareEnd" : "close");});
window.prism.onHexError(message=>{if (hexDialog.open) hexMessage.textContent=message;});
