"use strict";

function createEditorTools(scope,revealSource) {
    let editor;
    const $ = id => scope.querySelector("[data-ui="+id+"]");
    const gutter = $("gutter"), form = $("find-bar"), query = $("query"), replacement = $("replacement");
    const result = $("find-result");
    const rectangle = createRectangle();
    let showNumbers = false;
    let lastText, lineCount = 1;

    function refresh() {
        rectangle.draw(editor);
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
        rectangle.clear(editor);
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
        const block = rectangle.selection(input);
        const from = lineStart(original,start);
        const to = start === end ? original.length : lineEnd(original,end-1,false);
        const rows = block ? block.ranges : original.slice(from,to).split("\n");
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
        dialog.querySelector("p").textContent = (block ? "Прямоугольное выделение. Строк: " : "Строк: ")+rows.length+". Короткие строки дополняются пробелами.";
        dialog.addEventListener("close",()=>{ dialog.remove(); if (input.isConnected && !input.hidden) input.focus(); },{once:true});
        dialog.querySelector('[value=cancel]').addEventListener("click",()=>dialog.close());
        dialog.querySelector("form").addEventListener("submit",event=>{
            event.preventDefault();
            const error = dialog.querySelector("[role=alert]");
            try {
                if (editor !== input || input.value !== original || !input.isConnected || (block && rectangle.selection(input) !== block)) {
                    throw Error("Документ изменился. Откройте редактор столбца снова.");
                }
                const data = new FormData(event.currentTarget);
                const literal = data.get("literal");
                if (rows.length > 100000) throw Error("Выберите не более 100 000 строк за одну операцию.");
                const values = event.submitter?.value === "numbers"
                    ? columnSequence(data.get("initial"),data.get("step"),data.get("repeats"),Number(data.get("radix")),data.get("pad"),rows.length)
                    : Array(rows.length).fill(literal);
                const change = block ? rectangleEdit(original,rows,values) : columnEdit(original,from,start,rows,values);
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
        rectangle.clear(editor);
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
        rectangle.clear(editor);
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
            rectangle.detach(editor);
            editor?.removeEventListener("keydown",escape);
            editor?.removeEventListener("scroll",refresh);
            editor?.removeEventListener("input",refresh);
            editor = input;
            if (editor) {
                editor.addEventListener("keydown",escape);
                editor.addEventListener("scroll",refresh);
                editor.addEventListener("input",refresh);
                observer.observe(editor);
                rectangle.attach(editor);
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

const columnGraphemes = new Intl.Segmenter(undefined,{granularity:"grapheme"});
const rectangleLimit = 512, rectangleColumnLimit = 65536;

function rectangleBoundary(row,goal,trailing,tabWidth) {
    let column=0, offset=0;
    for (const {segment} of columnGraphemes.segment(row)) {
        if (column>=goal) break;
        const next=column+(segment==="\t"?tabWidth-column%tabWidth:1);
        if (next>goal && !trailing) break;
        column=next;
        offset+=segment.length;
    }
    return {column,offset};
}

function createRectangle() {
    // One overlay per pane, but the live rectangle belongs to the textarea/document.
    const states=new WeakMap(), metrics=document.createElement("canvas").getContext("2d");
    const overlay=document.createElement("div");
    overlay.className="rectangle-selection";
    overlay.hidden=true;
    overlay.setAttribute("aria-hidden","true");
    document.querySelector("#buffers").append(overlay);
    let drag, frame=0;
    function selection(input) {
        const state=input && states.get(input);
        return state?.original===input?.value ? state : null;
    }
    function clear(input) { if(input) states.delete(input); overlay.hidden=true; }
    function geometry(input) {
        const css=getComputedStyle(input), box=input.getBoundingClientRect();
        metrics.font=css.fontSize+" "+css.fontFamily;
        return {box, left:parseFloat(css.paddingLeft)-input.scrollLeft,
            top:parseFloat(css.paddingTop)-input.scrollTop, line:parseFloat(css.lineHeight),
            unit:metrics.measureText(" ").width, tabWidth:parseInt(css.tabSize,10)||4};
    }
    function columns(row,goal,g,hit=false) {
        let column=0,x=0;
        for(const {segment} of columnGraphemes.segment(row)) {
            if(hit ? column>=rectangleColumnLimit : column>=goal) break;
            const tab=segment==="\t";
            const tabPixels=g.unit*g.tabWidth;
            const width=tab ? tabPixels-(x%tabPixels) : metrics.measureText(segment).width;
            const steps=tab ? g.tabWidth-column%g.tabWidth : 1;
            const delta=hit ? (goal-x)/width : (goal-column)/steps;
            if(delta<1 && width>0) return hit ? column+Math.max(0,Math.round(delta*steps)) : x+Math.max(0,delta)*width;
            x+=width; column+=steps;
        }
        return hit ? column+Math.max(0,Math.round((goal-x)/g.unit)) : x+Math.max(0,goal-column)*g.unit;
    }
    function point(input,pointX,pointY,rows,g) {
        const row=Math.min(rows.length-1,Math.max(0,Math.floor((pointY-g.box.top-g.top)/g.line)));
        return {row,column:Math.min(rectangleColumnLimit,columns(rows[row],Math.max(0,pointX-g.box.left-g.left),g,true))};
    }
    function draw(input) {
        const state=selection(input);
        if(!state || input.hidden || !input.clientWidth) {overlay.hidden=true; return;}
        const g=geometry(input);
        Object.assign(overlay.style,{left:g.box.left+"px",top:g.box.top+"px",width:input.clientWidth+"px",height:input.clientHeight+"px"});
        const bars=[];
        const first=Math.max(0,Math.floor(-g.top/g.line)), last=Math.ceil((input.clientHeight-g.top)/g.line);
        for(const range of state.ranges) {
            if(range.row<first || range.row>=last) continue;
            const row=state.rows[range.row];
            const left=g.left+columns(row,range.left,g), right=g.left+columns(row,range.right,g);
            if(right<0 || left>=input.clientWidth) continue;
            const bar=document.createElement("span");
            Object.assign(bar.style,{left:left+"px",top:(g.top+range.row*g.line)+"px",width:Math.max(2,right-left)+"px",height:g.line+"px"});
            bars.push(bar);
        }
        overlay.replaceChildren(...bars);
        overlay.hidden=bars.length===0;
    }
    function update(input,x,y) {
        const {anchor,rows,starts,original}=drag, g=geometry(input);
        const end=point(input,x,y,rows,g);
        end.row=Math.max(anchor.row-rectangleLimit+1,Math.min(anchor.row+rectangleLimit-1,end.row));
        const left=Math.min(anchor.column,end.column),right=Math.max(anchor.column,end.column);
        const ranges=[];
        for(let i=Math.min(anchor.row,end.row);i<=Math.max(anchor.row,end.row);i++){
            const row=rows[i], a=rectangleBoundary(row,left,false,g.tabWidth);
            const b=left===right ? a : rectangleBoundary(row,right,true,g.tabWidth);
            ranges.push({row:i,at:starts[i]+a.offset,remove:b.offset-a.offset,
                left:a.offset===row.length?left:a.column,right:b.offset===row.length?Math.max(right,b.column):b.column,
                padding:a.offset===row.length?Math.max(0,left-a.column):0});
        }
        states.set(input,{original,rows,ranges});
        draw(input);
    }
    function stop(input) {
        if(drag?.input!==input) return;
        const id=drag.id;
        drag=null;
        cancelAnimationFrame(frame);
        if(input.hasPointerCapture(id)) input.releasePointerCapture(id);
    }
    function autoscroll() {
        const {input,x,y}=drag, {left,right,top,bottom}=input.getBoundingClientRect();
        const delta=(value,min,max)=>Math.max(-45,Math.min(45,value<min?value-min:value>max?value-max:0));
        const dx=delta(x,left,right), dy=delta(y,top,bottom);
        if(dx || dy) {input.scrollBy(dx,dy); update(input,x,y);}
        frame=requestAnimationFrame(autoscroll);
    }
    function down(event) {
        const input=event.currentTarget;
        if(!event.altKey || event.button!==0) {clear(input); return;}
        event.preventDefault();
        input.focus();
        const original=input.value, rows=original.split("\n");
        let offset=0;
        const starts=rows.map(row=>{const start=offset; offset+=row.length+1; return start;});
        const g=geometry(input), anchor=point(input,event.clientX,event.clientY,rows,g);
        const start=starts[anchor.row]+rectangleBoundary(rows[anchor.row],anchor.column,false,g.tabWidth).offset;
        input.setSelectionRange(start,start);
        drag={input,anchor,rows,starts,original,id:event.pointerId,x:event.clientX,y:event.clientY};
        input.setPointerCapture(event.pointerId);
        update(input,drag.x,drag.y);
        frame=requestAnimationFrame(autoscroll);
    }
    function move(event) {
        if(drag?.id!==event.pointerId) return;
        drag.x=event.clientX; drag.y=event.clientY;
        update(event.currentTarget,drag.x,drag.y);
    }
    function up(event) {if(drag?.id===event.pointerId) stop(event.currentTarget);}
    function edit(event) {stop(event.currentTarget); clear(event.currentTarget);}
    function key(event) {
        const input=event.currentTarget;
        if(!selection(input) || ["Alt","Control","Shift","Meta"].includes(event.key) || (event.altKey && event.key.toLowerCase()==="c")) return;
        if(event.key==="Escape") event.preventDefault();
        edit(event);
    }
    const listeners={pointerdown:down,pointermove:move,pointerup:up,pointercancel:up,lostpointercapture:up,input:edit,keydown:key};
    return {draw,clear,selection,attach(input) {
        for(const [name,fn] of Object.entries(listeners)) input.addEventListener(name,fn);
    },detach(input) {
        if(!input) return;
        stop(input);
        for(const [name,fn] of Object.entries(listeners)) input.removeEventListener(name,fn);
    }};
}

function rectangleEdit(original,ranges,values) {
    const encoder=new TextEncoder(), sizes=new Map();
    let budget=4*1024*1024-encoder.encode(original).length;
    ranges.forEach(({at,remove,padding},i)=>{
        const value=values[i];
        if(!value || /[\0\r\n\v\f\u0085\u2028\u2029]/.test(value)) throw Error("Введите непустую строку без переносов.");
        if(!sizes.has(value)) sizes.set(value,encoder.encode(value).length);
        budget+=encoder.encode(original.slice(at,at+remove)).length-padding-sizes.get(value);
    });
    if(budget<0) throw Error("После вставки документ превысит 4 МБ.");
    return spliceColumnEdits(original,ranges.map(({at,remove,padding},i)=>({at,remove,text:" ".repeat(padding)+values[i]})));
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
    const step=(column,grapheme)=>column+(grapheme==="\t"?4-column%4:1);
    let column=0;
    for (const {segment} of columnGraphemes.segment(original.slice(from,caret))) column=step(column,segment);
    const encoder=new TextEncoder(), sizes=new Map();
    let budget=4*1024*1024-encoder.encode(original).length, offset=from;
    const changes=rows.map((row,index)=>{
        const value=values[index];
        if (!value || /[\0\r\n\v\f\u0085\u2028\u2029]/.test(value)) throw Error("Введите непустую строку без переносов.");
        let local=0,display=0,after=0;
        for (const {segment} of columnGraphemes.segment(row)) {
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
    return spliceColumnEdits(original,changes);
}
function spliceColumnEdits(original,changes) {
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
