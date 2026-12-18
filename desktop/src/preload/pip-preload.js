const { contextBridge, ipcRenderer } = require("electron");

contextBridge.exposeInMainWorld("pineplayPip", {
  control: (action, value) => ipcRenderer.invoke("pip:control", { action, value }),
  onMeta: (handler) => {
    const fn = (_ev, data) => handler(data);
    ipcRenderer.on("pip:meta", fn);
    return () => ipcRenderer.removeListener("pip:meta", fn);
  },
});
