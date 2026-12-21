const { contextBridge, ipcRenderer } = require("electron");

contextBridge.exposeInMainWorld("pineRemoteHost", {
  sendSignal: (payload) => ipcRenderer.invoke("remote-host:signal", payload),
  reportState: (state) => ipcRenderer.invoke("remote-host:state", state),
  onCommand: (handler) => {
    const listener = (_event, cmd) => handler(cmd);
    ipcRenderer.on("remote-host:command", listener);
    return () => ipcRenderer.removeListener("remote-host:command", listener);
  },
});
