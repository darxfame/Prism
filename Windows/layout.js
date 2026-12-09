"use strict";

function createReadingLayout(scope, frame, group, notify) {
    const $ = id => scope.querySelector("[data-ui="+id+"]");
    const surface = $("preview-surface"), horizontal = $("horizontal-ruler"), vertical = $("vertical-ruler");
    const indentInput = $("indent"), alignmentSelect = $("alignment");
    const key = group ? "prism.windows.view.right" : "prism.windows.view";
    const defaults = {left:null, end:null, height:100, indent:0, alignment:"left"};
    const bound = (value,min,max) => Math.min(max,Math.max(min,value));
    let prior;
    try { prior = JSON.parse(localStorage.getItem(key) || "{}"); } catch { prior = {}; }
    if (!prior || typeof prior !== "object") prior = {};
    let visible = prior.visible === true;
    let layout = {...defaults};
    if (Number.isFinite(prior.left) && Number.isFinite(prior.end)) {
        layout.left = bound(prior.left,2,70);
        layout.end = bound(prior.end,layout.left+28,98);
    }
    if (Number.isFinite(prior.height)) layout.height = bound(prior.height,35,100);
    if (Number.isFinite(prior.indent)) layout.indent = bound(prior.indent,-80,100);
    if (["left","center","right","justify"].includes(prior.alignment)) layout.alignment = prior.alignment;

    function save() {
        try { localStorage.setItem(key,JSON.stringify({...layout,visible})); } catch {}
    }
    function edges() {
        const width = Math.max(160,frame.clientWidth);
        const auto = Math.min(34,Math.max(24,(width-760)/2)*100/width);
        return [layout.left ?? auto, layout.end ?? (100-auto)];
    }
    function marker(id,value,min,max,style) {
        const button = $(id);
        button.style[style] = value+"%";
        button.setAttribute("aria-valuemin",String(min));
        button.setAttribute("aria-valuemax",String(max));
        button.setAttribute("aria-valuenow",String(Math.round(value)));
        button.setAttribute("aria-valuetext",Math.round(value)+" %");
    }
    function refresh() {
        for (const node of [horizontal,vertical,$("ruler-controls")]) node.hidden = !visible;
        surface.style.setProperty("--ruler-frame-width",visible ? "calc(100% - 22px)" : "100%");
        surface.style.setProperty("--reading-height",layout.height+"%");
        indentInput.value = String(layout.indent);
        alignmentSelect.value = layout.alignment;
        const [left,end] = edges();
        marker("ruler-left",left,2,end-28,"left");
        marker("ruler-right",end,left+28,98,"left");
        marker("ruler-height",layout.height,35,100,"top");
        $("ruler-span").style.left = left+"%";
        $("ruler-span").style.width = (end-left)+"%";
        notify({left:layout.left,right:layout.end === null ? null : 100-layout.end,alignment:layout.alignment,indent:layout.indent});
    }
    function move(id,value) {
        const [left,end] = edges();
        if (id === "ruler-left") { layout.left = bound(value,2,end-28); layout.end = end; }
        else if (id === "ruler-right") { layout.left = left; layout.end = bound(value,left+28,98); }
        else layout.height = bound(value,35,100);
        refresh(); save();
    }
    function bindMarker(id,track,axis) {
        const button = $(id);
        let pointer;
        const drag = event => {
            const rect = track.getBoundingClientRect();
            const size = axis === "x" ? rect.width : rect.height;
            if (size <= 0) return;
            const relative = axis === "x" ? event.clientX-rect.left : event.clientY-rect.top;
            move(id,relative*100/size);
        };
        button.addEventListener("pointerdown",event => {
            if (event.button !== 0) return;
            pointer = event.pointerId;
            button.setPointerCapture(pointer);
            event.preventDefault();
        });
        button.addEventListener("pointermove",event => { if (event.pointerId === pointer) drag(event); });
        for (const event of ["pointerup","lostpointercapture","pointercancel"]) button.addEventListener(event,() => { pointer=undefined; });
        button.addEventListener("keydown",event => {
            const [left,end] = edges();
            const value = id === "ruler-left" ? left : id === "ruler-right" ? end : layout.height;
            const delta = ({ArrowLeft:-1,ArrowRight:1,ArrowUp:axis==="x"?1:-1,ArrowDown:axis==="x"?-1:1})[event.key];
            if (delta === undefined) return;
            event.preventDefault();
            move(id,value+delta*(event.shiftKey ? 5 : 1));
        });
    }
    bindMarker("ruler-left",horizontal,"x");
    bindMarker("ruler-right",horizontal,"x");
    bindMarker("ruler-height",vertical,"y");
    function toggle() { visible=!visible; refresh(); save(); }
    $("ruler-reset").addEventListener("click",() => { layout={...defaults}; refresh(); save(); });
    indentInput.addEventListener("change",() => { layout.indent=bound(Number(indentInput.value)||0,-80,100);refresh();save(); });
    alignmentSelect.addEventListener("change",() => { layout.alignment=alignmentSelect.value;refresh();save(); });
    new ResizeObserver(refresh).observe(surface);

    queueMicrotask(refresh);
    return {refresh,toggle,get visible() { return visible; }};
}

function createWorkspaceZoom() {
    const $ = id => document.getElementById(id);
    const key = "prism.windows.zoom";
    let prior;
    try { prior = JSON.parse(localStorage.getItem("prism.windows.view") || "{}")?.zoom; } catch {}
    let zoom = Number(localStorage.getItem(key) || prior || 1.15);
    if (!Number.isFinite(zoom)) zoom = 1.15;
    function setZoom(value) {
        zoom = Math.round(Math.min(2.5,Math.max(0.7,value))*100)/100;
        $("zoom-level").textContent = Math.round(zoom*100)+" %";
        $("zoom-in").disabled = zoom>=2.5;
        $("zoom-out").disabled = zoom<=0.7;
        void window.prism.zoom(zoom).catch(() => {});
        window.dispatchEvent(new Event("prism-page-zoom"));
        localStorage.setItem(key,String(zoom));
    }
    function command(name) {
        if (name === "zoomIn") setZoom(zoom+0.1);
        else if (name === "zoomOut") setZoom(zoom-0.1);
        else if (name === "zoomReset") setZoom(1);
    }
    $("zoom-out").addEventListener("click",() => command("zoomOut"));
    $("zoom-in").addEventListener("click",() => command("zoomIn"));
    $("zoom-reset").addEventListener("click",() => command("zoomReset"));
    let lastWheel = 0;
    function wheel(delta) {
        const now = performance.now();
        if (now-lastWheel < 45 && lastWheel !== 0) return;
        lastWheel = now;
        command(delta<0?"zoomIn":"zoomOut");
    }
    window.addEventListener("wheel",event => {
        if (!event.ctrlKey || !event.deltaY) return;
        event.preventDefault();
        wheel(Math.sign(event.deltaY));
    },{passive:false});
    setZoom(zoom);
    return {command,wheel,get level() { return zoom; }};
}
