"use strict";

const hexLimit = 64 * 1024 * 1024, editLimit = 4096, copyLimit = 1024 * 1024;
const widths = [8,16,32], pageRows = 16;

function hexBytes(value) {
    if (typeof value !== "string" || value.length > editLimit*3) throw new Error("За раз можно ввести до 4 КБ.");
    const digits = value.replace(/\s+/g,"");
    if (digits.length > editLimit*2 || digits.length%2 || /[^0-9a-f]/i.test(digits)) {
        throw new Error("Введите пары цифр HEX, например 00 FF 0D 0A (до 4 КБ).");
    }
    return Buffer.from(digits,"hex");
}

class HexDocument {
    #undo = [];
    #redo = [];
    constructor(file,bytes) {
        this.file = file;
        this.bytes = bytes;
        this.original = bytes;
        this.dirty = false;
    }

    page(offset,width) {
        if (!widths.includes(width) || !Number.isSafeInteger(offset) || offset<0) throw new Error("Некорректное смещение.");
        const size = pageRows*width;
        const start = Math.floor(Math.min(offset,Math.max(0,this.bytes.length-1))/size)*size;
        return {file:this.file,length:this.bytes.length,start, bytes:Array.from(this.bytes.subarray(start,start+size)),
            dirty:this.dirty,undo:this.#undo.length>0,redo:this.#redo.length>0};
    }

    #range(start,count,limit) {
        if (!Number.isSafeInteger(start) || !Number.isSafeInteger(count) || start<0 || count<0 ||
            count>limit || start>this.bytes.length-count) throw new Error("Диапазон выходит за пределы файла или лимита операции.");
        return this.bytes.subarray(start,start+count);
    }

    #apply(start,remove,data) {
        const previous = this.#range(start,remove,editLimit);
        if (previous.equals(data)) return false;
        if (this.bytes.length-remove+data.length>hexLimit) throw new Error("Размер Hex-файла не может превышать 64 МБ.");
        if (remove===data.length) {
            if (this.bytes===this.original) this.bytes=Buffer.from(this.bytes);
            data.copy(this.bytes,start);
        } else {
            this.bytes=Buffer.concat([this.bytes.subarray(0,start),data,this.bytes.subarray(start+remove)]);
        }
        this.dirty=!this.bytes.equals(this.original);
        return true;
    }

    edit(start,remove,value) {
        const before = Buffer.from(this.#range(start,remove,editLimit)), after = hexBytes(value);
        if (!this.#apply(start,remove,after)) return;
        this.#undo.push({start,before,after});
        if (this.#undo.length>32) this.#undo.shift();
        this.#redo=[];
    }

    step(redo) {
        const from=redo ? this.#redo : this.#undo, to=redo ? this.#undo : this.#redo;
        const edit=from.at(-1);
        if (!edit) return null;
        const before=redo ? edit.before : edit.after, after=redo ? edit.after : edit.before;
        this.#apply(edit.start,before.length,after);
        to.push(from.pop());
        return edit.start;
    }

    copy(start,count) {
        return this.#range(start,count,copyLimit).toString("hex").toUpperCase().replace(/(..)(?!$)/g,"$1 ");
    }

    find(value,start) {
        const bytes=hexBytes(value);
        if (!bytes.length || !Number.isSafeInteger(start) || start<0 || start>this.bytes.length) {
            throw new Error("Введите байты для поиска и смещение в пределах файла.");
        }
        const offset=this.bytes.indexOf(bytes,start);
        return {offset:offset<0 && start>0 ? this.bytes.indexOf(bytes) : offset,count:bytes.length};
    }

    saved(file) {
        this.file=file;
        this.original=this.bytes;
        this.dirty=false;
    }
}

module.exports={HexDocument,hexLimit};
