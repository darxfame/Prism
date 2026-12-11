"use strict";

const {Worker,isMainThread,parentPort,workerData}=require("node:worker_threads");
const {matches}=require("./workspace-search.cjs");

class WorkspaceMatchError extends Error {}

if (!isMainThread) {
    const pattern=new RegExp(workerData.source,workerData.flags);
    parentPort.on("message",({text,limit})=>{
        try { parentPort.postMessage(matches(text,pattern,limit,workerData.replacement)); }
        catch (error) { parentPort.postMessage({error:error.message}); }
    });
}

function regexMatcher(pattern,replacement) {
    const worker=new Worker(__filename,{workerData:{source:pattern.source,flags:pattern.flags,replacement},
        resourceLimits:{maxOldGenerationSizeMb:128}});
    let deadline, pending, failure;
    function finish(error,result) {
        if (!pending) return;
        const {timer,resolve,reject}=pending;
        pending=undefined;
        clearTimeout(timer);
        if (error) reject(new WorkspaceMatchError(error));
        else resolve(result);
    }
    worker.on("message",result=>finish(result.error,result));
    worker.on("error",()=>{failure="Не удалось выполнить регулярный поиск.";finish(failure);});
    worker.on("exit",()=>{failure ??= "Регулярный поиск прерван.";finish(failure);});
    return {
        scan(text,limit) {
            deadline ??= Date.now()+15000;
            const elapsed=deadline-Date.now();
            const timedOut="Регулярный поиск остановлен по времени. Упростите выражение или сузьте область.";
            if (failure || elapsed<=0) throw new WorkspaceMatchError(failure ?? timedOut);
            return new Promise((resolve,reject)=>{
                const timer=setTimeout(()=>{failure=timedOut;finish(failure);},Math.min(elapsed,1500));
                pending={timer,resolve,reject};
                worker.postMessage({text,limit});
            });
        },
        close() { return worker.terminate(); }
    };
}

module.exports={regexMatcher,WorkspaceMatchError};
