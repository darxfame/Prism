"use strict";

const fs = require("node:fs/promises");
const path = require("node:path");

const fileLimit = 1024, resultLimit = 500, byteBudget = 128 * 1024 * 1024;

const replacementLimit=20000, replacementBudget=32*1024*1024;

function workspacePattern(query,matchCase,wholeWord,regex=false,multiline=false,dotAll=false) {
    if (typeof query!=="string" || !query.length || query.length>256 || /[\0\r\n]/.test(query)) {
        throw new Error("Введите от 1 до 256 символов для поиска.");
    }
    const source=regex ? query : RegExp.escape(query);
    const word="[\\p{L}\\p{M}\\p{N}\\p{Pc}]";
    try {
        return new RegExp(wholeWord ? "(?<!"+word+")(?:"+source+")(?!"+word+")" : source,
            "gu"+(matchCase ? "" : "i")+(regex && multiline ? "m" : "")+(regex && dotAll ? "s" : ""));
    } catch { throw new Error("Некорректное регулярное выражение."); }
}

function replacementText(value,regex) {
    if (typeof value!=="string" || value.length>4096 || /[\0\r\n\v\f\u0085\u2028\u2029]/.test(value)
        || !value.isWellFormed()) throw new Error("Введите до 4096 символов замены без переносов строк.");
    if (!regex) return value;
    const tokens=[], escapes={"$":"$","\\":"\\",n:"\n",t:"\t"};
    let literal="";
    for (let i=0;i<value.length;i++) {
        const c=value[i];
        if (c==="\\") {
            const escaped=value[++i];
            if (!Object.hasOwn(escapes,escaped)) throw new Error("Допустимые экранирования в замене: \\$, \\\\, \\n и \\t.");
            literal+=escapes[escaped];
        } else if (c==="$" && /[0-9]/.test(value[i+1] ?? "")) {
            let number=value[++i];
            if (/[0-9]/.test(value[i+1] ?? "")) number+=value[++i];
            if (literal) tokens.push(literal);
            literal="";
            tokens.push(Number(number));
        } else literal+=c;
    }
    if (literal) tokens.push(literal);
    return tokens;
}

function expandReplacement(tokens,match) {
    const parts=[];
    let size=0;
    for (const token of tokens) {
        if (typeof token==="number" && token>=match.length) throw new Error("В шаблоне замены указана отсутствующая группа $"+token+".");
        const part=typeof token==="number" ? match[token] ?? "" : token;
        if ((size+=part.length)>4096) throw new Error("После подстановки замена одного совпадения превышает 4096 символов.");
        parts.push(part);
    }
    return parts.join("");
}

function matches(text,pattern,limit,replacement) {
    const results=[];
    let line=1, start=0, end=text.indexOf("\n"), payload=0;
    pattern.lastIndex=0;
    for (const match of text.matchAll(pattern)) {
        const value=match[0], after=Array.isArray(replacement) ? expandReplacement(replacement,match) : replacement;
        if (value===after) continue;
        while (end!==-1 && end<match.index) {
            start=end+1;
            end=text.indexOf("\n",start);
            line++;
        }
        const snippet=Math.max(start,match.index-45), matchEnd=match.index+value.length;
        const hit={start:match.index,value,line,column:match.index-start+1,
            snippet:(snippet>start?"…":"")+text.slice(snippet,Math.min(end===-1?text.length:end,match.index+125))};
        if (after!==undefined) {
            if (value.length>4096) throw new Error("Совпадение превышает 4096 символов и не помещается в предпросмотр.");
            hit.after=after;
            hit.beforeContext=text.slice(snippet,match.index);
            hit.afterContext=text.slice(matchEnd,matchEnd+45).split("\n",1)[0];
            payload+=(value.length+after.length+hit.beforeContext.length+hit.afterContext.length)*2;
            if (payload>replacementBudget) throw new Error("Предпросмотр слишком велик. Сузьте область поиска.");
        }
        results.push(hit);
        if (results.length>=limit) break;
    }
    return {hits:results,payload};
}

function applyPatches(text,ranges,limit) {
    const from=ranges[0].start, parts=[], changes=[];
    let cursor=from, length=text.length;
    for (const {start,value:before,after} of ranges) {
        const end=start+before.length;
        if (start<cursor || start>text.length || text.slice(start,end)!==before) throw new Error("Исходный текст изменился.");
        length+=after.length-before.length;
        if (length>limit) throw new Error("После замены файл превысит 4 МБ.");
        parts.push(text.slice(cursor,start),after);
        changes.push({start,end,length:after.length});
        cursor=end;
    }
    return {from,to:cursor,text:parts.join(""),changes};
}

async function folderEntries(root, recursive, extensions) {
    const paths = [], folders = [root];
    let entries = 0, skipped = 0;
    for (const dir of folders) {
        try {
            for await (const entry of await fs.opendir(dir)) {
                if (++entries > fileLimit) return {paths, skipped, limited:true};
                if (entry.name.startsWith(".")) continue;
                const file = path.join(dir,entry.name);
                if (recursive && entry.isDirectory()) folders.push(file);
                else if (entry.isFile() && (!extensions.size || extensions.has(path.extname(entry.name).slice(1).toLowerCase()))) paths.push(file);
            }
        } catch (error) {
            if (dir===root) throw error;
            skipped++;
        }
    }
    return {paths, skipped, limited:false};
}

module.exports = {workspacePattern,replacementText,applyPatches,replacementLimit,replacementBudget,matches,folderEntries,fileLimit,resultLimit,byteBudget};
