"use strict";

function createEditorTools(scope,revealSource) {
    let editor;
    const $ = id => scope.querySelector("[data-ui="+id+"]");
    const gutter = $("gutter"), form = $("find-bar"), query = $("query"), replacement = $("replacement");
    const result = $("find-result");
    let showNumbers = false;
    let lastText, lineCount = 1;

    function refresh() {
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
        const edit = lineEdit(value,a,b,command);
        if (!edit || value.slice(edit.from,edit.to) === edit.text) return;
        replace(edit.from,edit.to,edit.text);
        editor.setSelectionRange(edit.start,edit.end);
    }

    function showColumnEditor() {
        const input = editor;
        const original = input.value, start = input.selectionStart, end = input.selectionEnd;
        const from = lineStart(original,start);
        const to = start === end ? original.length : lineEnd(original,end-1,false);
        const rows = original.slice(from,to).split("\n");
        const dialog = document.createElement("dialog");
        dialog.className = "column-dialog";
        dialog.setAttribute("aria-label","Редактор столбца");
        dialog.innerHTML = '<form><h2>Редактор столбца</h2><p></p><div class="column-fields">'
            + '<label>Текст <input name="literal" type="text" autofocus></label>'
            + '<label>Начальное число <input name="initial" inputmode="numeric" value="1"></label>'
            + '<label>Шаг <input name="step" inputmode="numeric" value="1"></label>'
            + '<label>Повтор каждого <input name="repeats" inputmode="numeric" value="1"></label>'
            + '<label>Основание <select name="radix"><option>10</option><option>16</option><option>8</option><option>2</option></select></label>'
            + '<label>Заполнение <select name="pad"><option value="">Без заполнения</option><option value="0">Нулями</option><option value=" ">Пробелами</option></select></label>'
            + '</div><p role="alert"></p><div class="column-actions"><button type="submit" value="text">Вставить текст</button>'
            + '<button type="submit" value="numbers">Вставить числа</button><button type="button" value="cancel">Отмена</button></div></form>';
        dialog.querySelector("p").textContent = "Строк: "+rows.length+". Короткие строки дополняются пробелами.";
        dialog.addEventListener("close",()=>{ dialog.remove(); if (input.isConnected && !input.hidden) input.focus(); },{once:true});
        dialog.querySelector('[value=cancel]').addEventListener("click",()=>dialog.close());
        dialog.querySelector("form").addEventListener("submit",event=>{
            event.preventDefault();
            const error = dialog.querySelector("[role=alert]");
            try {
                if (editor !== input || input.value !== original || !input.isConnected) {
                    throw Error("Документ изменился. Откройте редактор столбца снова.");
                }
                const data = new FormData(event.currentTarget);
                const literal = data.get("literal");
                if (rows.length > 100000) throw Error("Выберите не более 100 000 строк за одну операцию.");
                const values = event.submitter?.value === "numbers"
                    ? columnSequence(data.get("initial"),data.get("step"),data.get("repeats"),Number(data.get("radix")),data.get("pad"),rows.length)
                    : Array(rows.length).fill(literal);
                const change = columnEdit(original,from,start,rows,values);
                dialog.close();
                revealSource();
                replace(change.from,change.to,change.text);
                editor.setSelectionRange(change.start,change.start);
            } catch (reason) { error.textContent = reason.message; }
        });
        document.body.append(dialog);
        dialog.showModal();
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

    function closeFind() { form.hidden = true; editor.focus(); }
    const actions = {find:openFind,findNext:() => find(),findPrev:() => find(true),columnEditor:showColumnEditor};
    for (const name of ["moveUp","moveDown","duplicate","deleteLines","joinLines","sortLines","sortDown","sortInteger","reverseLines","deduplicateLines","trimLines"]) actions[name] = () => editLines(name);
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
            if (editor) {
                editor.addEventListener("keydown",escape);
                editor.addEventListener("scroll",refresh);
                editor.addEventListener("input",refresh);
                observer.observe(editor);
            }
            result.textContent = "";
        }
        refresh();
    }
    return {refresh,setEditor,setNumbers(value) { showNumbers = value; refresh(); },command(name) {
        if (!Object.hasOwn(actions,name)) return false;
        if (editor) actions[name]();
        return true;
    }};
}

function lineStart(text,at) { return at===0 ? 0 : text.lastIndexOf("\n",at-1)+1; }
function lineEnd(text,at,include=true) {
    const n=text.indexOf("\n",at);
    return n<0 ? text.length : n+Number(include);
}
function signed64(value) {
    const min=-(1n<<63n), max=(1n<<63n)-1n;
    if (value<min || value>max) throw Error("Число выходит за диапазон 64-битных целых.");
    return value;
}
function decimal64(text) {
    const raw=String(text).trim();
    if (!/^[+-]?[0-9]+$/.test(raw)) throw Error("Введите целые начальное число, шаг и число повторов.");
    const negative=raw.startsWith("-");
    const digits=raw.replace(/^[+-]?0*/,"");
    if (digits.length>19) throw Error("Число выходит за диапазон 64-битных целых.");
    return signed64(BigInt((negative?"-":"")+(digits||"0")));
}
function columnSequence(initial,step,repeats,radix,pad,rows) {
    const start=decimal64(initial), increment=decimal64(step), repeat=decimal64(repeats);
    if (repeat<=0n) throw Error("Число повторов должно быть положительным.");
    const values=Array.from({length:rows},(_,row)=>{
        const delta=signed64(increment*(BigInt(row)/repeat));
        return signed64(start+delta).toString(radix).toUpperCase();
    });
    if (!pad) return values;
    const width=values.reduce((n,value)=>Math.max(n,value.length),0);
    return values.map(value=>pad==="0" && value.startsWith("-") ? "-"+value.slice(1).padStart(width-1,"0") : value.padStart(width,pad));
}
function columnEdit(original,from,caret,rows,values) {
    const segmenter=new Intl.Segmenter(undefined,{granularity:"grapheme"});
    const step=(column,grapheme)=>column+(grapheme==="\t"?4-column%4:1);
    let column=0;
    for (const {segment} of segmenter.segment(original.slice(from,caret))) column=step(column,segment);
    const encoder=new TextEncoder(), sizes=new Map();
    let budget=4*1024*1024-encoder.encode(original).length, offset=from;
    const changes=rows.map((row,index)=>{
        const value=values[index];
        if (!value || /[\0\r\n\v\f\u0085\u2028\u2029]/.test(value)) throw Error("Введите непустую строку без переносов.");
        let local=0,display=0,after=0;
        for (const {segment} of segmenter.segment(row)) {
            if (display===column) break;
            const next=step(display,segment);
            if (next>column) {after=next-column; break;}
            display=next; local+=segment.length;
        }
        const remove=Number(after>0);
        if (!sizes.has(value)) sizes.set(value,encoder.encode(value).length);
        budget-=column-display+after+sizes.get(value)-remove;
        if (budget<0) throw Error("После вставки документ превысит 4 МБ.");
        const change={at:offset+local,remove,text:" ".repeat(column-display)+value+" ".repeat(after)};
        offset+=row.length+1;
        return change;
    });
    let cursor=changes[0].at;
    const parts=[];
    for (const change of changes) {
        parts.push(original.slice(cursor,change.at),change.text);
        cursor=change.at+change.remove;
    }
    return {from:changes[0].at,to:cursor,text:parts.join(""),start:changes[0].at+changes[0].text.length};
}
function lineEdit(value,a,b,command) {
    const caret=a===b;
    const perLine=["moveUp","moveDown","duplicate","deleteLines"].includes(command);
    const from=caret && !perLine ? 0 : lineStart(value,a);
    const to=lineEnd(value,caret && !perLine ? Math.max(0,value.length-1) : caret ? a : b-1);
    const source=value.slice(from,to);
    const ending=source.endsWith("\n") ? "\n" : "";
    const edit=(lo,hi,text,start=caret?lo+Math.min(text.length,Math.max(0,a-lo)):lo,end=caret?start:lo+text.length)=>
        ({from:lo,to:hi,text,start,end});
    if (command==="deleteLines") return edit(from,to,"",from,from);
    if (command==="joinLines") {
        const lo=caret?from:a, hi=caret?to:b;
        const prior=lo>0 && value[lo-1]===" ";
        const text=(prior?" ":"")+value.slice(lo,hi);
        return edit(lo,hi,text.replace(/( *)\n+/g,(_match,spaces)=>spaces || " ").slice(Number(prior)));
    }
    if (command==="duplicate") {
        const prefix=ending?"":"\n", start=to+prefix.length+a-from;
        return edit(to,to,prefix+source,start,start+b-a);
    }
    if (command==="moveUp" && from>0) {
        const prev=lineStart(value,from-1), previous=value.slice(prev,from-1);
        const moved=source.slice(0,source.length-ending.length)+"\n";
        const start=caret?prev+a-from:prev;
        return edit(prev,to,moved+previous+ending,start,caret?start:prev+moved.length);
    }
    if (command==="moveDown" && to<value.length) {
        const next=lineEnd(value,to), following=value.slice(to,next);
        const last=following.endsWith("\n")?"\n":"";
        const moved=following.slice(0,following.length-last.length)+"\n";
        const start=from+moved.length+(caret?a-from:0);
        return edit(from,next,moved+source.slice(0,source.length-1)+last,start,caret?start:next);
    }
    const rows=source.slice(0,source.length-ending.length).split("\n");
    if (command==="sortLines" || command==="sortDown") {
        const encoder=new TextEncoder(), keys=new Map(rows.map(row=>[row,encoder.encode(row)]));
        const direction=command==="sortLines"?1:-1;
        rows.sort((a,b)=>{
            const x=keys.get(a),y=keys.get(b);
            for (let i=0;i<Math.min(x.length,y.length);i++) if (x[i]!==y[i]) return direction*(x[i]-y[i]);
            return direction*(x.length-y.length);
        });
    } else if (command==="sortInteger") {
        const keys=new Map(rows.map(row=>{
            const raw=row.trimStart().match(/^[+-]?[0-9]+/)?.[0] ?? "0";
            const negative=raw.startsWith("-"), digits=raw.replace(/^[+-]?0*/,"");
            const key=digits.length>19 ? (negative?-(1n<<63n):(1n<<63n)-1n) : BigInt((negative?"-":"")+(digits||"0"));
            return [row,key<-(1n<<63n)?-(1n<<63n):key>(1n<<63n)-1n?(1n<<63n)-1n:key];
        }));
        rows.sort((a,b)=>keys.get(a)<keys.get(b)?-1:keys.get(a)>keys.get(b)?1:0);
    } else if (command==="reverseLines") rows.reverse();
    else if (command==="deduplicateLines") return edit(from,to,[...new Set(rows)].join("\n")+ending);
    else if (command==="trimLines") return edit(from,to,rows.map(row=>row.replace(/[ \t]+$/,"")).join("\n")+ending);
    else return null;
    return edit(from,to,rows.join("\n")+ending);
}
