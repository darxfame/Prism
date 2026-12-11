"use strict";

const fs = require("node:fs/promises");
const path = require("node:path");

const fileLimit = 1024, resultLimit = 500, byteBudget = 128 * 1024 * 1024;

function literalPattern(query, matchCase, wholeWord) {
    if (typeof query !== "string" || !query.length || query.length > 256 || /[\0\r\n]/.test(query)) {
        throw new Error("Введите от 1 до 256 символов для поиска.");
    }
    const literal = RegExp.escape(query);
    const word = "[\\p{L}\\p{M}\\p{N}\\p{Pc}]";
    return new RegExp(wholeWord ? "(?<!"+word+")"+literal+"(?!"+word+")" : literal, matchCase ? "gu" : "giu");
}

function matches(text, pattern, limit, replacement) {
    const results = [];
    let line = 1, start = 0, end = text.indexOf("\n");
    pattern.lastIndex = 0;
    for (const match of text.matchAll(pattern)) {
        if (match[0]===replacement) continue;
        while (end !== -1 && end < match.index) {
            start = end+1;
            end = text.indexOf("\n",start);
            line++;
        }
        const snippet = Math.max(start,match.index-45);
        results.push({start:match.index,value:match[0],line,column:match.index-start+1,
            snippet:(snippet>start?"…":"")+text.slice(snippet,Math.min(end===-1?text.length:end,match.index+125)),
            ...(replacement===undefined ? {} : {beforeContext:text.slice(snippet,match.index),
                afterContext:text.slice(match.index+match[0].length,Math.min(end===-1?text.length:end,match.index+match[0].length+45))})});
        if (results.length >= limit) break;
    }
    return results;
}

const replacementLimit=20000;

function literalReplacement(value) {
    if (typeof value!=="string" || value.length>4096 || /[\0\r\n\v\f\u0085\u2028\u2029]/.test(value)
        || !value.isWellFormed()) throw new Error("Введите до 4096 символов замены без переносов строк.");
    return value;
}

function applyLiteral(text,ranges,value,limit) {
    const from=ranges[0].start, parts=[];
    let cursor=from, length=text.length;
    for (const {start,value:before} of ranges) {
        if (start<cursor || text.slice(start,start+before.length)!==before) throw new Error("Исходный текст изменился.");
        length+=value.length-before.length;
        if (length>limit) throw new Error("После замены файл превысит 4 МБ.");
        parts.push(text.slice(cursor,start),value);
        cursor=start+before.length;
    }
    return {from,to:cursor,text:parts.join("")};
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

module.exports = {literalPattern, literalReplacement, applyLiteral, replacementLimit, matches, folderEntries, fileLimit, resultLimit, byteBudget};
