"use strict";

function createEditorTools(scope,revealSource) {
    let editor;
    const $ = id => scope.querySelector("[data-ui="+id+"]");
    const gutter = $("gutter"), form = $("find-bar"), query = $("query"), replacement = $("replacement");
    const result = $("find-result");
    const rectangle = createRectangle(onRectangleClipboard,deleteRectangle);
    let showNumbers = false;
    let lastText, starts = [];
    function sourceStarts() {
        const text = editor.value;
        if (lastText!==text) {
            lastText=text;
            starts=[0];
            for (let i=text.indexOf("\n"); i!==-1; i=text.indexOf("\n",i+1)) starts.push(i+1);
        }
        return starts;
    }
    function notice(message) { document.getElementById("status").textContent=message; }
    function reveal(at) {
        revealSource();
        rectangle.clear(editor);
        editor.focus();
        editor.setSelectionRange(at,at);
        const line = lineNumber(sourceStarts(),at);
        editor.scrollTop=Math.max(0,line*parseFloat(getComputedStyle(editor).lineHeight)-editor.clientHeight/3);
        editor.dispatchEvent(new Event("scroll"));
    }

    function refresh() {
        rectangle.draw(editor);
        const marked = lineBookmarks.get(editor)?.marks;
        gutter.hidden = !showNumbers && !marked?.size;
        gutter.classList.toggle("markers-only",!showNumbers);
        if (gutter.hidden || !editor?.clientHeight) return;
        const offsets=sourceStarts();
        const style = getComputedStyle(editor);
        const lineHeight = parseFloat(style.lineHeight), padding = parseFloat(style.paddingTop);
        const first = Math.max(0, Math.floor((editor.scrollTop-padding)/lineHeight));
        const count = Math.ceil(editor.clientHeight/lineHeight)+2;
        const rows = [];
        for (let line=first; line<Math.min(offsets.length, first+count); line++) {
            const row = document.createElement("span");
            row.textContent = showNumbers ? line+1 : "";
            row.dataset.offset=offsets[line];
            row.dataset.marked=String(!!marked?.has(offsets[line]));
            row.title=(marked?.has(offsets[line]) ? "Снять закладку" : "Поставить закладку")+" · строка "+(line+1);
            row.style.top = (padding + line*lineHeight - editor.scrollTop)+"px";
            rows.push(row);
        }
        gutter.replaceChildren(...rows);
    }

    function replace(start, end, text, select = false, marks,input=editor) {
        rectangle.clear(input);
        if (input.value.slice(start,end) === text) return;
        const bookmarks = lineBookmarks.get(input);
        if (bookmarks) bookmarks.edit={start,end,marks};
        input.focus();
        input.setSelectionRange(start,end);
        // Chromium preserves the native Undo stack for insertText, unlike assigning value or setRangeText.
        if (document.execCommand(text ? "insertText" : "delete", false, text) && select) {
            input.setSelectionRange(start,start+text.length);
        }
        if (bookmarks) bookmarks.edit=null;
    }

    // Literal replacements and column fills don't add or remove any line breaks.
    function replacePreservingLines(start, end, text,input=editor) {
        const saved=lineBookmarks.get(input)?.marks;
        let marks;
        if (saved?.size) {
            const before=input.value, after=before.slice(0,start)+text+before.slice(end);
            marks=new Set();
            let from=0, to=0;
            for (const at of [...saved].sort((a,b)=>a-b)) {
                while (from<at) {
                    const oldBreak=before.indexOf("\n",from), newBreak=after.indexOf("\n",to);
                    if (oldBreak<0 || newBreak<0 || oldBreak>=at) throw Error("Не удалось сохранить позиции закладок.");
                    from=oldBreak+1;
                    to=newBreak+1;
                }
                marks.add(to);
            }
        }
        replace(start,end,text,false,marks,input);
    }

    function editLines(command) {
        revealSource();
        const value = editor.value, a = editor.selectionStart, b = editor.selectionEnd;
        const edit = lineEdit(value,a,b,command);
        if (!edit || value.slice(edit.from,edit.to) === edit.text) return;
        const marks=lineBookmarks.get(editor)?.marks;
        const reordered=marks?.size ? reorderBookmarks(marks,value,edit,command) : undefined;
        replace(edit.from,edit.to,edit.text,false,reordered);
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
                replacePreservingLines(change.from,change.to,change.text);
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
            const before=editor.value;
            let count=0, start=0, end=0;
            const next=before.replace(regex,(match,at)=>{
                if (count++===0) start=at;
                end=at+match.length;
                return replacement.value;
            });
            if (count) replacePreservingLines(start,end,next.slice(start,next.length-(before.length-end)));
            result.textContent = "Замен: "+count;
        } else {
            const a = editor.selectionStart, b = editor.selectionEnd;
            regex.lastIndex = a;
            const match = regex.exec(editor.value);
            if (match?.index === a && a+match[0].length === b) replacePreservingLines(a,b,replacement.value);
            find();
        }
    }

    async function onRectangleClipboard(input,operation,clipboardData) {
        const state=rectangle.selection(input);
        if (!state || input!==editor) return;
        const {original,ranges}=state;
        try {
            let values;
            if (operation==="paste") {
                const response=clipboardData ? {text:clipboardData.getData("text/plain")} : await window.prism.textClipboard();
                if (response?.error) throw Error(response.error);
                if (!response?.text) return;
                const lines=response.text.replace(/\r\n?/g,"\n").split("\n");
                if (lines.length===ranges.length+1 && lines.at(-1)==="") lines.pop();
                if (lines.length!==1 && lines.length!==ranges.length) throw Error("Число строк в буфере должно совпадать с выделением.");
                values=lines.length===1 ? Array(ranges.length).fill(lines[0]) : lines;
            } else {
                if (!ranges.some(range=>range.remove)) return;
                const text=ranges.map(({at,remove})=>original.slice(at,at+remove)).join("\n");
                if (clipboardData) clipboardData.setData("text/plain",text);
                else {
                    const response=await window.prism.textClipboard(text);
                    if (response?.error) throw Error(response.error);
                }
                if (operation==="copy") return;
                values=Array(ranges.length).fill("");
            }
            if (input!==editor || input!==document.activeElement || rectangle.selection(input)!==state) {
                throw Error("Текст или выделение изменились. Повторите команду.");
            }
            const edit=rectangleEdit(original,ranges,values,true);
            replacePreservingLines(edit.from,edit.to,edit.text);
            input.setSelectionRange(edit.start,edit.start);
        } catch (error) { notice(error.message); }
    }

    function deleteRectangle(input,backward) {
        const block=rectangle.selection(input);
        if (!block || input!==editor) return;
        const {original,rows,starts}=block;
        const wide=block.ranges.some(range=>range.left!==range.right || range.remove);
        const ranges=wide ? block.ranges : block.ranges.map(range=>{
            if (range.padding) return backward ? {...range,padding:range.padding-1} : range;
            const offset=range.at-starts[range.row], row=rows[range.row];
            const index=offset-Number(backward);
            const target=index>=0 && index<row.length ? columnGraphemes.segment(row).containing(index) : null;
            return target ? {...range,at:starts[range.row]+target.index,remove:target.segment.length} : range;
        });
        if (ranges.some(range=>range.remove)) {
            const change=spliceColumnEdits(original,ranges.map(({at,remove})=>({at,remove,text:""})));
            const expected=original.slice(0,change.from)+change.text+original.slice(change.to);
            replacePreservingLines(change.from,change.to,change.text);
            if (input.value!==expected) return;
        } else if (wide || !backward) return;
        rectangle.resume(input,{...block,ranges},0);
    }

    function setMarks(marks) {
        if (marks.size>bookmarkLimit) { notice("Лимит: 10 000 закладок в документе."); return; }
        lineBookmarks.set(editor,{marks,text:editor.value,undo:[],redo:[]});
        refresh();
    }
    function toggleBookmark(at = lineStart(editor.value,editor.selectionStart)) {
        const marks=new Set(lineBookmarks.get(editor)?.marks);
        if (!marks.delete(at)) marks.add(at);
        setMarks(marks);
    }
    function jumpBookmark(backward = false) {
        const marks=[...lineBookmarks.get(editor)?.marks ?? []].sort((a,b)=>a-b);
        if (!marks.length) { notice("В этой вкладке нет закладок."); return; }
        const at=lineStart(editor.value,editor.selectionStart);
        reveal(backward ? marks.findLast(mark=>mark<at) ?? marks.at(-1) : marks.find(mark=>mark>at) ?? marks[0]);
    }
    function markMatches() {
        const regex=pattern();
        if (!regex) return;
        const marks=new Set(lineBookmarks.get(editor)?.marks), offsets=sourceStarts();
        for (const match of editor.value.matchAll(regex)) {
            marks.add(offsets[lineNumber(offsets,match.index)]);
            if (marks.size>bookmarkLimit) break;
        }
        setMarks(marks);
        result.textContent=marks.size>bookmarkLimit ? "Лимит: 10 000 закладок." : "Закладок: "+marks.size;
    }
    async function bookmarkLines(command) {
        const input=editor, before=input.value, state=lineBookmarks.get(input);
        if (!state?.marks.size) { notice("В этой вкладке нет закладок."); return; }
        const offsets=sourceStarts(), output=[], marks=new Set();
        let size=0, clip;
        try {
            if (command==="copy" || command==="cut") {
                const text=[...state.marks].sort((a,b)=>a-b).map(at=>before.slice(at,lineEnd(before,at,false))).join("\n");
                const response=await window.prism.textClipboard(text);
                if (response?.error) throw Error(response.error);
            } else if (command==="paste") {
                const response=await window.prism.textClipboard();
                if (response?.error) throw Error(response.error);
                clip=response?.text?.replace(/\r\n?|\r/g,"\n");
                if (!clip) return;
            }
            if (command==="copy") return;
            if (input!==editor || before!==input.value || state!==lineBookmarks.get(input)) {
                throw Error("Текст или закладки изменились. Повторите команду.");
            }
            for (let i=0;i<offsets.length;i++) {
                const at=offsets[i], end=offsets[i+1] ?? before.length, marked=state.marks.has(at);
                if ((command==="removeUnmarked" && !marked) || ((command==="cut" || command==="remove") && marked)) continue;
                if (marked) marks.add(size);
                const row=marked && clip!==undefined ? clip+(end>at && before[end-1]==="\n"?"\n":"") : before.slice(at,end);
                size+=row.length;
                if (size>4*1024*1024) throw Error("После вставки документ превысит 4 МБ.");
                output.push(row);
            }
            const caret=Math.min(size,input.selectionStart);
            replace(0,before.length,output.join(""),false,marks);
            input.setSelectionRange(caret,caret);
        } catch (error) { notice(error.message); }
    }

    gutter.addEventListener("pointerdown",event=>{
        const row=event.target.closest("[data-offset]");
        if (!editor || !row || event.button!==0) return;
        event.preventDefault();
        editor.focus();
        toggleBookmark(Number(row.dataset.offset));
    });
    function goToLine() {
        const input=editor, offsets=sourceStarts();
        const dialog=document.getElementById("go-to-line"), field=dialog.querySelector("input");
        field.max=offsets.length;
        field.value=lineNumber(offsets,input.selectionStart)+1;
        dialog.querySelector("output").textContent="Всего строк: "+offsets.length;
        dialog.querySelector("form").onsubmit=event=>{
            event.preventDefault();
            if (input!==editor) { dialog.close(); return; }
            const at=sourceStarts()[field.valueAsNumber-1];
            if (at===undefined) return;
            dialog.close();
            reveal(at);
        };
        dialog.showModal();
        field.select();
    }

    function closeFind() { form.hidden = true; editor.focus(); }
    const actions = {find:openFind,findNext:() => find(),findPrev:() => find(true),columnEditor:showColumnEditor,
        bookmarkToggle:()=>toggleBookmark(), bookmarkNext:()=>jumpBookmark(), bookmarkPrevious:()=>jumpBookmark(true),
        bookmarkClear:()=>setMarks(new Set()), bookmarkInvert:()=>{
            const marks=lineBookmarks.get(editor)?.marks;
            setMarks(new Set(sourceStarts().filter(at=>!marks?.has(at)).slice(0,bookmarkLimit+1)));
        }, goToLine};
    for (const name of ["moveUp","moveDown","duplicate","deleteLines","joinLines","sortLines","sortDown","sortInteger","reverseLines","deduplicateLines","trimLines"]) actions[name] = () => editLines(name);
    for (const name of ["copy","cut","paste","remove","removeUnmarked"]) actions["bookmark:"+name]=()=>bookmarkLines(name);
    $("find-bookmark").addEventListener("click",markMatches);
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
    function onEdit(event) {
        updateBookmarks(editor,event.inputType);
        refresh();
    }
    function beforeEdit(event) {
        const block=rectangle.selection(editor);
        if (block && !event.isComposing && event.cancelable &&
            (event.inputType==="deleteContentBackward" || event.inputType==="deleteContentForward")) {
            event.preventDefault();
            deleteRectangle(editor,event.inputType==="deleteContentBackward");
            return;
        }
        if (block && event.inputType==="insertText" && event.cancelable && !event.isComposing && event.data) {
            event.preventDefault();
            try {
                const {original,ranges}=block;
                const change=rectangleEdit(original,ranges,Array(ranges.length).fill(event.data));
                const expected=original.slice(0,change.from)+change.text+original.slice(change.to);
                replacePreservingLines(change.from,change.to,change.text);
                if (editor.value===expected) rectangle.resume(editor,block,event.data.length);
            } catch (error) { notice(error.message); }
            return;
        }
        const state=lineBookmarks.get(editor);
        if (state && !state.edit) state.hint={start:editor.selectionStart,end:editor.selectionEnd,inputType:event.inputType};
    }
    const observer = new ResizeObserver(refresh);
    function setEditor(input) {
        if (editor !== input) {
            observer.disconnect();
            rectangle.detach(editor);
            editor?.removeEventListener("keydown",escape);
            editor?.removeEventListener("scroll",refresh);
            editor?.removeEventListener("beforeinput",beforeEdit);
            editor?.removeEventListener("input",onEdit);
            editor = input;
            if (editor) {
                editor.addEventListener("keydown",escape);
                editor.addEventListener("scroll",refresh);
                editor.addEventListener("beforeinput",beforeEdit);
                editor.addEventListener("input",onEdit);
                observer.observe(editor);
                rectangle.attach(editor);
            }
            result.textContent = "";
        }
        refresh();
    }
    function replaceWorkspaceRange(input,edit) {
        const syncMarks=event=>updateBookmarks(input,event.inputType);
        if (input!==editor) input.addEventListener("input",syncMarks);
        try {
            const saved=lineBookmarks.get(input)?.marks;
            let marks;
            if (saved?.size) {
                const before=input.value, after=before.slice(0,edit.from)+edit.text+before.slice(edit.to);
                marks=new Set();
                let i=0, delta=0;
                for (const at of [...saved].sort((a,b)=>a-b)) {
                    while (i<edit.changes.length && edit.changes[i].start<at && edit.changes[i].end<=at) {
                        const {start,end,length}=edit.changes[i++];
                        delta+=length-(end-start);
                    }
                    const range=edit.changes[i];
                    const position=range && range.start<at ? range.start : at;
                    marks.add(lineStart(after,position+delta));
                }
            }
            replace(edit.from,edit.to,edit.text,false,marks,input);
        } finally { input.removeEventListener("input",syncMarks); }
    }
    return {refresh,setEditor,replaceWorkspaceRange,setNumbers(value) { showNumbers = value; refresh(); },command(name) {
        if (!Object.hasOwn(actions,name)) return false;
        if (editor) actions[name]();
        return true;
    }};
}

const columnGraphemes = new Intl.Segmenter(undefined,{granularity:"grapheme"});
const rectangleLimit = 512, rectangleColumnLimit = 65536;
const rectangleStates = new WeakMap();
const rectangleKeys = new Set(["ArrowLeft","ArrowRight","ArrowUp","ArrowDown","Home","End","PageUp","PageDown"]);

function rectangleDocument(input) {
    const original=input.value, rows=original.split("\n");
    let offset=0;
    const starts=rows.map(row=>{const start=offset; offset+=row.length+1; return start;});
    return {original,rows,starts};
}

function rectangleColumnAt(row,offset,tabWidth) {
    let column=0;
    for (const {segment,index} of columnGraphemes.segment(row)) {
        if (index+segment.length>offset || column>=rectangleColumnLimit) break;
        column+=segment==="\t" ? tabWidth-column%tabWidth : 1;
    }
    return Math.min(rectangleColumnLimit,column);
}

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

function createRectangle(onClipboard,onDelete) {
    // One overlay per pane, but the live rectangle belongs to the textarea/document.
    const metrics=document.createElement("canvas").getContext("2d");
    const overlay=document.createElement("div");
    overlay.className="rectangle-selection";
    overlay.hidden=true;
    overlay.setAttribute("aria-hidden","true");
    document.querySelector("#buffers").append(overlay);
    let drag, frame=0;
    function selection(input) {
        const state=input && rectangleStates.get(input);
        return state?.original===input?.value ? state : null;
    }
    function clear(input) { if(input) rectangleStates.delete(input); overlay.hidden=true; }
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
    function point(pointX,pointY,rows,g) {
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
    function update(input,{anchor,rows,starts,original},end,g) {
        end.row=Math.max(0,Math.min(rows.length-1,end.row));
        end.column=Math.max(0,Math.min(rectangleColumnLimit,end.column));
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
        rectangleStates.set(input,{original,rows,starts,anchor,end,ranges});
        draw(input);
    }
    function updatePointer(input) {
        const g=geometry(input);
        update(input,drag,point(drag.x,drag.y,drag.rows,g),g);
    }
    function extend(input,key) {
        const g=geometry(input), state=selection(input) ?? rectangleDocument(input);
        const {rows,starts}=state;
        const caret=input.selectionDirection==="backward" ? input.selectionStart : input.selectionEnd;
        const row=lineNumber(starts,caret);
        const anchor=state.anchor ?? {row,column:rectangleColumnAt(rows[row],caret-starts[row],g.tabWidth)};
        const end={...(state.end ?? anchor)};
        const page=Math.max(1,Math.floor(input.clientHeight/g.line)-1);
        switch (key) {
        case "ArrowLeft": end.column--; break;
        case "ArrowRight": end.column++; break;
        case "ArrowUp": end.row--; break;
        case "ArrowDown": end.row++; break;
        case "PageUp": end.row-=page; break;
        case "PageDown": end.row+=page; break;
        case "Home": end.column=0; break;
        case "End": end.column=rectangleColumnAt(rows[end.row],rows[end.row].length,g.tabWidth); break;
        }
        update(input,{...state,anchor},end,g);
        const at=starts[end.row]+rectangleBoundary(rows[end.row],end.column,false,g.tabWidth).offset;
        input.setSelectionRange(at,at);
        const y=parseFloat(getComputedStyle(input).paddingTop)+end.row*g.line;
        if (y<input.scrollTop) input.scrollTop=y;
        else if (y+g.line>input.scrollTop+input.clientHeight) input.scrollTop=y+g.line-input.clientHeight;
        const x=columns(rows[end.row],end.column,g)+parseFloat(getComputedStyle(input).paddingLeft);
        if (x<input.scrollLeft) input.scrollLeft=x;
        else if (x+g.unit>input.scrollLeft+input.clientWidth) input.scrollLeft=x+g.unit-input.clientWidth;
        draw(input);
    }

    function resume(input,block,length) {
        const data=rectangleDocument(input), g=geometry(input);
        let delta=0;
        const ranges=block.ranges.map(range=>{
            const added=length ? range.padding+length : 0;
            const padding=length ? 0 : range.padding;
            const at=range.at+delta+added;
            delta+=added-range.remove;
            const col=rectangleColumnAt(data.rows[range.row],at-data.starts[range.row],g.tabWidth)+padding;
            return {row:range.row,at,remove:0,left:col,right:col,padding};
        });
        const base=ranges.find(range=>range.row===block.anchor.row) ?? ranges[0];
        const tip=ranges.find(range=>range.row===block.end.row) ?? ranges.at(-1);
        rectangleStates.set(input,{...data,ranges,anchor:{row:base.row,column:base.left},end:{row:tip.row,column:tip.left}});
        input.setSelectionRange(tip.at,tip.at);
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
        if(dx || dy) {input.scrollBy(dx,dy); updatePointer(input);}
        frame=requestAnimationFrame(autoscroll);
    }
    function down(event) {
        const input=event.currentTarget;
        if(!event.altKey || event.button!==0) {clear(input); return;}
        event.preventDefault();
        input.focus();
        const data=rectangleDocument(input), {rows,starts}=data;
        const g=geometry(input), anchor=point(event.clientX,event.clientY,rows,g);
        const start=starts[anchor.row]+rectangleBoundary(rows[anchor.row],anchor.column,false,g.tabWidth).offset;
        input.setSelectionRange(start,start);
        drag={...data,input,anchor,id:event.pointerId,x:event.clientX,y:event.clientY};
        input.setPointerCapture(event.pointerId);
        updatePointer(input);
        frame=requestAnimationFrame(autoscroll);
    }
    function move(event) {
        if(drag?.id!==event.pointerId) return;
        drag.x=event.clientX; drag.y=event.clientY;
        updatePointer(event.currentTarget);
    }
    function up(event) {if(drag?.id===event.pointerId) stop(event.currentTarget);}
    function edit(event) {stop(event.currentTarget); clear(event.currentTarget);}
    function clipboardEvent(event) {
        const input=event.currentTarget;
        if (!selection(input) || !event.clipboardData) return;
        event.preventDefault();
        onClipboard(input,event.type,event.clipboardData);
    }
    const clipboardKeys = {KeyC:"copy",KeyX:"cut",KeyV:"paste"};
    function key(event) {
        const input=event.currentTarget;
        const clipboardCommand=clipboardKeys[event.code];
        if (selection(input) && clipboardCommand && (event.ctrlKey || event.metaKey) && !event.altKey && !event.shiftKey) {
            event.preventDefault();
            if (!event.repeat) onClipboard(input,clipboardCommand);
            return;
        }
        if (event.altKey && event.shiftKey && !event.ctrlKey && !event.metaKey && !event.isComposing && rectangleKeys.has(event.key)) {
            event.preventDefault();
            stop(input);
            extend(input,event.key);
            return;
        }
        if (selection(input) && !event.isComposing && (event.key==="Backspace" || event.key==="Delete")) {
            event.preventDefault();
            stop(input);
            if (!event.altKey && !event.ctrlKey && !event.metaKey && !event.shiftKey) onDelete(input,event.key==="Backspace");
            return;
        }
        if (!selection(input) || ["Alt","Control","Shift","Meta"].includes(event.key) ||
            (event.altKey && event.key.toLowerCase()==="c") ||
            (!event.altKey && !event.ctrlKey && !event.metaKey && [...event.key].length===1)) return;
        if(event.key==="Escape") event.preventDefault();
        edit(event);
    }
    const listeners={pointerdown:down,pointermove:move,pointerup:up,pointercancel:up,lostpointercapture:up,input:edit,keydown:key,
        copy:clipboardEvent,cut:clipboardEvent,paste:clipboardEvent};
    return {draw,clear,selection,resume,attach(input) {
        for(const [name,fn] of Object.entries(listeners)) input.addEventListener(name,fn);
    },detach(input) {
        if(!input) return;
        stop(input);
        for(const [name,fn] of Object.entries(listeners)) input.removeEventListener(name,fn);
    }};
}

// Bound the text allocation here; Save checks bytes in the document's actual encoding.
const columnEditLimit = 4 * 1024 * 1024;
const columnSizeError = "Текст после вставки слишком большой для редактора столбца.";

function rectangleEdit(original,ranges,values,allowEmpty=false) {
    let budget=columnEditLimit-original.length;
    ranges.forEach(({remove,padding},i)=>{
        const value=values[i];
        if (typeof value!=="string" || (!value && !allowEmpty) || /[\0\r\n\v\f\u0085\u2028\u2029]/.test(value)) throw Error("Введите текст без переносов и управляющих символов.");
        budget+=remove-(value ? padding+value.length : 0);
    });
    if(budget<0) throw Error(columnSizeError);
    return spliceColumnEdits(original,ranges.map(({at,remove,padding},i)=>({at,remove,text:values[i] ? " ".repeat(padding)+values[i] : ""})));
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
    let budget=columnEditLimit-original.length, offset=from;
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
        budget-=column-display+after+value.length-remove;
        if (budget<0) throw Error(columnSizeError);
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

const lineBookmarks = new WeakMap(), bookmarkLimit = 10000;
function lineNumber(offsets,at) {
    let lo=0, hi=offsets.length;
    while (lo+1<hi) {
        const mid=(lo+hi)>>1;
        if (offsets[mid]<=at) lo=mid; else hi=mid;
    }
    return lo;
}

function updateBookmarks(input,inputType) {
    const state=lineBookmarks.get(input);
    if (!state) return;
    const before=state.text, text=input.value, edit=state.edit ?? state.hint, marks=state.edit?.marks;
    state.hint=null;
    if (before===text) return;
    state.text=text;
    const redo=inputType==="historyRedo", undo=inputType==="historyUndo";
    if (redo || undo) {
        const source=redo?state.redo:state.undo, target=redo?state.undo:state.redo;
        const at=source.findLastIndex(entry=>(redo?entry.after:entry.before)===text);
        if (at>=0) {
            state.marks=redo ? source[at].newMarks : source[at].oldMarks;
            target.push(...source.splice(at).reverse());
            return;
        }
        state.undo=[]; state.redo=[];
    }
    let start=edit?.start ?? 0, end=edit?.end ?? 0, plus=text.length-before.length+end-start;
    if (edit && start===end && plus<0) {
        if (edit.inputType==="deleteContentBackward") start=Math.max(0,start+plus);
        if (edit.inputType==="deleteContentForward") end=Math.min(before.length,end-plus);
        plus=text.length-before.length+end-start;
    }
    if (!edit || plus<0 || before.slice(0,start)!==text.slice(0,start) || before.slice(end)!==text.slice(start+plus)) {
        start=0;
        const length=Math.min(before.length,text.length);
        while (start<length && before.charCodeAt(start)===text.charCodeAt(start)) start++;
        end=before.length;
        let after=text.length;
        while (end>start && after>start && before.charCodeAt(end-1)===text.charCodeAt(after-1)) {end--; after--;}
        plus=after-start;
    }
    const next=marks ?? new Set();
    if (!marks) for (const offset of state.marks) {
        if (offset<start) next.add(offset);
        else if (offset>=end) next.add(lineStart(text,offset+plus-(end-start)));
        else if (end<lineEnd(before,offset)) next.add(lineStart(text,start+plus));
        else if (offset===start && plus) next.add(lineStart(text,start));
    }
    if (!undo && !redo) {
        state.redo=[];
        // Cap bookmark snapshots; Chromium still owns the text Undo stack.
        if (before.length+text.length<=512000 && state.marks.size+next.size<=2000 && (state.marks.size || next.size)) {
            state.undo.push({before,after:text,oldMarks:state.marks,newMarks:next});
            if (state.undo.length>8) state.undo.shift();
        } else state.undo=[];
    }
    state.marks=next;
}

function reorderBookmarks(marks,text,edit,command) {
    const moves=["moveUp","moveDown","reverseLines","sortLines","sortDown","sortInteger","deduplicateLines","trimLines"];
    if (!moves.includes(command)) return undefined;
    const old=text.slice(edit.from,edit.to).replace(/\n$/,"").split("\n");
    const rows=edit.text.replace(/\n$/,"").split("\n");
    const selected=new Set();
    let at=edit.from;
    old.forEach((value,i)=>{ if (marks.has(at)) selected.add(i); at+=value.length+1; });
    const output=new Set([...marks].filter(at=>at<edit.from || at>=edit.to).map(at=>at>=edit.to
        ? at+edit.text.length-(edit.to-edit.from) : at));
    const occurrences=new Map();
    if (command.startsWith("sort") || command==="deduplicateLines") {
        old.forEach((value,i)=>{
            if (!occurrences.has(value)) occurrences.set(value,[]);
            occurrences.get(value).push(i);
        });
    }
    const cursors=new Map();
    at=edit.from;
    rows.forEach((value,i)=>{
        const ordinal=cursors.get(value) ?? 0;
        const original=command==="moveUp" ? (i+1)%old.length : command==="moveDown" ? (i+old.length-1)%old.length
            : command==="reverseLines" ? old.length-1-i : command==="trimLines" ? i : occurrences.get(value)?.[ordinal];
        if (selected.has(original) || (command==="deduplicateLines" && occurrences.get(value)?.some(row=>selected.has(row)))) output.add(at);
        cursors.set(value,ordinal+1);
        at+=value.length+1;
    });
    return output;
}
