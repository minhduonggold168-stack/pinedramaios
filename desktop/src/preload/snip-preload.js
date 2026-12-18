const { contextBridge, ipcRenderer } = require("electron");

contextBridge.exposeInMainWorld("pineplaySnip", {
  complete: (rect) => ipcRenderer.invoke("snip:complete", rect),
  cancel: () => ipcRenderer.invoke("snip:cancel"),
  onInit: (handler) => {
    const fn = (_ev, data) => handler(data);
    ipcRenderer.on("snip:init", fn);
    return () => ipcRenderer.removeListener("snip:init", fn);
  },
});
