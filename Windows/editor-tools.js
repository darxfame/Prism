"use strict";

function createEditorTools(revealSource) {
    let editor;
    const $ = id => document.getElementById(id);
    const gutter = $("gutter"), form = $("find-bar"), query = $("query"), replacement = $("replacement");
    const result = $("find-result"), numbers = $("numbers");
    let showNumbers = localStorage.getItem("prism.lineNumbers") === "1";
    let lastText, lineCount = 1;

    function refresh() {
        numbers.setAttribute("aria-pressed", String(showNumbers));
        gutter.hidden = !showNumbers;
        if (!showNumbers || !editor?.clientHeight) return;
        if (lastText !== editor.value) {
            lastText = editor.value;
            lineCount = lastText.split("\n").length;
        }
        const style = getComputedStyle(editor);
        const lineHeight = parseFloat(style.lineHeight), padding = parseFloat(style.paddingTop);
        const first = Math.max(0, Math.floor((editor.scrollTop-padding)/lineHeight));
        const count = Math.ceil(editor.clientHeight/lineHeight)+2;
        const rows = [];
        for (let line=first; line<Math.min(lineCount, first+count); line++) {
            const row = document.createElement("span");
            row.textContent = line+1;
            row.style.top = (padding + line*lineHeight - editor.scrollTop)+"px";
            rows.push(row);
        }
        gutter.replaceChildren(...rows);
    }

    function replace(start, end, text, select = false) {
        if (editor.value.slice(start,end) === text) return;
        editor.focus();
        editor.setSelectionRange(start,end);
        // Chromium preserves the native Undo stack for insertText, unlike assigning value or setRangeText.
        if (document.execCommand(text ? "insertText" : "delete", false, text) && select) {
            editor.setSelectionRange(start,start+text.length);
        }
    }

    function editLines(command) {
        revealSource();
        const value = editor.value, a = editor.selectionStart, b = editor.selectionEnd;
        const start = value.lastIndexOf("\n",a-1 < 0 ? 0 : a-1)+1;
        const from = a === 0 ? 0 : start;
        const last = value.indexOf("\n",a!==b && value[b-1]==="\n" ? b-1 : b);
        const end = last < 0 ? value.length : last;
        const text = value.slice(from,end);
        if (command === "moveUp" && from > 0) {
            const previous = from < 2 ? 0 : value.lastIndexOf("\n",from-2)+1;
            const sep = value.slice(previous,from);
            replace(previous,end,text+"\n"+sep.slice(0,-1));
            editor.setSelectionRange(previous + (a-from), previous + Math.min(b-from,text.length));
        } else if (command === "moveDown" && end < value.length) {
            const nl = value.indexOf("\n",end+1), next = nl < 0 ? value.length : nl;
            if (next === end+1 && next === value.length) return;
            const following = value.slice(end+1,next);
            replace(from,next,following+"\n"+text);
            const moved = from+following.length+1;
            editor.setSelectionRange(moved+(a-from), moved+Math.min(b-from,text.length));
        } else if (command === "duplicate") {
            if (end < value.length) replace(end+1,end+1,text+"\n",true);
            else replace(end,end,"\n"+text,true);
        } else if (command === "deleteLines") {
            replace(from > 0 && end === value.length ? from-1 : from, end < value.length ? end+1 : end,"");
        } else if (command === "joinLines") {
            if (text.includes("\n")) replace(from,end,text.replace(/[ \t]*\n[ \t]*/g," "),true);
            else if (end < value.length) {
                const leading = value.slice(end+1).match(/^[ \t]*/)[0].length;
                replace(end,end+1+leading," ");
            }
        } else if (command === "sortLines" && a!==b) {
            const collator = new Intl.Collator(undefined,{numeric:true});
            replace(from,end,text.split("\n").sort(collator.compare).join("\n"),true);
        } else if (command === "trimLines") {
            const lo = a===b ? 0 : from, hi = a===b ? value.length : end;
            replace(lo,hi,value.slice(lo,hi).replace(/[ \t]+$/gm,""),a!==b);
        }
    }

    function pattern() {
        if (!query.value) return null;
        const literal = query.value.replace(/[.*+?^\$\{\}()|[\]\\]/g,"\\$&");
        const word = "[\\p{L}\\p{M}\\p{N}\\p{Pc}]";
        return new RegExp($("find-word").checked ? "(?<!"+word+")"+literal+"(?!"+word+")" : literal,
            $("find-case").checked ? "gu" : "giu");
    }

    function openFind() {
        revealSource();
        form.hidden = false;
        const selected = editor.value.slice(editor.selectionStart,editor.selectionEnd);
        if (selected && !selected.includes("\n")) query.value = selected;
        query.select();
        result.textContent = "";
    }

    function find(backward = false) {
        if (form.hidden) { openFind(); return; }
        const regex = pattern();
        if (!regex) return;
        const min = editor.selectionStart, max = editor.selectionEnd;
        let first, last, target, total = 0;
        for (const match of editor.value.matchAll(regex)) {
            const entry = [match.index,match.index+match[0].length,++total];
            first ??= entry;
            last = entry;
            if (backward ? entry[1] <= min : entry[0] >= max) {
                if (backward || !target) target = entry;
            }
        }
        target ??= backward ? last : first;
        if (!target) { result.textContent = "Нет совпадений"; return; }
        editor.focus();
        editor.setSelectionRange(target[0],target[1]);
        const line = editor.value.slice(0,target[0]).split("\n").length-1;
        const height = parseFloat(getComputedStyle(editor).lineHeight);
        editor.scrollTop = Math.max(0,line*height-editor.clientHeight/3);
        result.textContent = target[2]+" / "+total;
        editor.dispatchEvent(new Event("scroll"));
    }

    function substitute(all) {
        const regex = pattern();
        if (!regex) return;
        if (all) {
            let count = 0;
            const next = editor.value.replace(regex,() => { count++; return replacement.value; });
            replace(0,editor.value.length,next);
            result.textContent = "Замен: "+count;
        } else {
            const a = editor.selectionStart, b = editor.selectionEnd;
            regex.lastIndex = a;
            const match = regex.exec(editor.value);
            if (match?.index === a && a+match[0].length === b) replace(a,b,replacement.value);
            find();
        }
    }

    function toggleNumbers() {
        showNumbers = !showNumbers;
        localStorage.setItem("prism.lineNumbers",showNumbers?"1":"0");
        refresh();
    }
    function closeFind() { form.hidden = true; editor.focus(); }
    const actions = {find:openFind,findNext:() => find(),findPrev:() => find(true),numbers:toggleNumbers};
    for (const name of ["moveUp","moveDown","duplicate","deleteLines","joinLines","sortLines","trimLines"]) actions[name] = () => editLines(name);
    $("find").addEventListener("click",openFind);
    numbers.addEventListener("click",toggleNumbers);
    $("find-close").addEventListener("click",closeFind);
    $("find-prev").addEventListener("click",() => find(true));
    $("replace-next").addEventListener("click",() => substitute(false));
    $("replace-all").addEventListener("click",() => substitute(true));
    form.addEventListener("submit",event => {event.preventDefault(); find();});
    form.addEventListener("keydown",event => {
        if (event.key === "Escape") {event.preventDefault(); closeFind();}
        else if (event.key === "Enter" && event.shiftKey) {event.preventDefault(); find(true);}
    });
    function escape(event) {
        if (event.key === "Escape" && !form.hidden) {event.preventDefault(); closeFind();}
    }
    const observer = new ResizeObserver(refresh);
    function setEditor(input) {
        if (editor !== input) {
            observer.disconnect();
            editor?.removeEventListener("keydown",escape);
            editor?.removeEventListener("scroll",refresh);
            editor?.removeEventListener("input",refresh);
            editor = input;
            editor.addEventListener("keydown",escape);
            editor.addEventListener("scroll",refresh);
            editor.addEventListener("input",refresh);
            observer.observe(editor);
            result.textContent = "";
        }
        refresh();
    }
    return {refresh,setEditor,command(name) {
        if (!Object.hasOwn(actions,name)) return false;
        if (editor || name === "numbers") actions[name]();
        return true;
    }};
}
