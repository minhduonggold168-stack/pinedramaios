import React, { useEffect, useRef, useState } from "react";
import * as THREE from "three";
import { OrbitControls } from "three/examples/jsm/controls/OrbitControls.js";
import { GLTFLoader } from "three/examples/jsm/loaders/GLTFLoader.js";
import { FolderOpen } from "lucide-react";
import { call, isTauri, localFileUrl, pickLocalFiles } from "../lib/tauri";

interface Props {
  initialAssetPath?: string | null;
}

export const ThreeMotionView: React.FC<Props> = ({ initialAssetPath }) => {
  const mountRef = useRef<HTMLDivElement>(null);
  const [assetPath, setAssetPath] = useState(initialAssetPath || "");
  const [mode, setMode] = useState<"glb" | "svg" | "image">("glb");
  const [svgMarkup, setSvgMarkup] = useState("");
  const [status, setStatus] = useState("Kéo chuột để xoay • Cuộn để zoom mô hình .glb (Three.js local)");
  const sceneGroupRef = useRef<THREE.Group | null>(null);

  useEffect(() => {
    const el = mountRef.current;
    if (!el || mode !== "glb") return;

    const scene = new THREE.Scene();
    scene.background = new THREE.Color(0x070b14);
    const camera = new THREE.PerspectiveCamera(45, el.clientWidth / Math.max(el.clientHeight, 1), 0.01, 500);
    camera.position.set(4, 3, 5);

    const renderer = new THREE.WebGLRenderer({ antialias: true });
    renderer.setSize(el.clientWidth, el.clientHeight);
    renderer.setPixelRatio(Math.min(window.devicePixelRatio, 2));
    el.innerHTML = "";
    el.appendChild(renderer.domElement);

    const controls = new OrbitControls(camera, renderer.domElement);
    controls.enableDamping = true;

    // Studio lighting + grid
    scene.add(new THREE.AmbientLight(0xffffff, 0.7));
    const key = new THREE.DirectionalLight(0xfff7ed, 1.4);
    key.position.set(6, 10, 8);
    scene.add(key);
    const rim = new THREE.DirectionalLight(0x38bdf8, 0.9);
    rim.position.set(-6, 4, -6);
    scene.add(rim);
    scene.add(new THREE.GridHelper(12, 12, 0x334155, 0x1e293b));

    const group = new THREE.Group();
    scene.add(group);
    sceneGroupRef.current = group;

    // Default placeholder mesh if no GLB loaded
    const demo = new THREE.Mesh(
      new THREE.TorusKnotGeometry(0.9, 0.28, 120, 16),
      new THREE.MeshStandardMaterial({ color: 0x38bdf8, metalness: 0.65, roughness: 0.28 })
    );
    group.add(demo);

    let rafId = 0;
    const animate = () => {
      rafId = requestAnimationFrame(animate);
      controls.update();
      renderer.render(scene, camera);
    };
    animate();

    const ro = new ResizeObserver(() => {
      const w = el.clientWidth;
      const h = Math.max(el.clientHeight, 1);
      camera.aspect = w / h;
      camera.updateProjectionMatrix();
      renderer.setSize(w, h);
    });
    ro.observe(el);

    return () => {
      cancelAnimationFrame(rafId);
      ro.disconnect();
      controls.dispose();
      renderer.dispose();
    };
  }, [mode]);

  const loadAsset = async (path: string) => {
    const clean = path.trim();
    if (!clean) return;
    setAssetPath(clean);
    const lower = clean.toLowerCase();
    if (lower.endsWith(".svg")) {
      setMode("svg");
      try {
        const res = await call<{ base64: string }>("load_local_asset_base64", { path: clean });
        setSvgMarkup(atob(res.base64));
        setStatus(`SVG Preview: ${clean}`);
      } catch (e) {
        setStatus(`Lỗi mở SVG: ${e}`);
      }
      return;
    }
    if (lower.endsWith(".png") || lower.endsWith(".jpg") || lower.endsWith(".jpeg")) {
      setMode("image");
      setStatus(`Ảnh Preview: ${clean}`);
      return;
    }

    setMode("glb");
    try {
      const url = localFileUrl(clean);
      const loader = new GLTFLoader();
      let loadSrc = url;
      if (isTauri()) {
        const res = await call<{ base64: string }>("load_local_asset_base64", { path: clean });
        loadSrc = `data:model/gltf-binary;base64,${res.base64}`;
      }
      loader.load(
        loadSrc,
        (gltf) => {
          const group = sceneGroupRef.current;
          if (!group) return;
          while (group.children.length > 0) group.remove(group.children[0]);
          const model = gltf.scene;
          const box = new THREE.Box3().setFromObject(model);
          const center = box.getCenter(new THREE.Vector3());
          const size = box.getSize(new THREE.Vector3());
          const maxDim = Math.max(size.x, size.y, size.z, 0.001);
          model.position.sub(center);
          model.scale.setScalar(2.6 / maxDim);
          group.add(model);
          setStatus(`Đã nạp mô hình 3D: ${clean}`);
        },
        undefined,
        (err) => setStatus(`Không nạp được GLB: ${String(err)}`)
      );
    } catch (e) {
      setStatus(`Lỗi đọc GLB: ${String(e)}`);
    }
  };

  useEffect(() => {
    if (initialAssetPath) void loadAsset(initialAssetPath);
  }, [initialAssetPath]);

  const handleBrowse = async () => {
    const files = await pickLocalFiles(false, [
      { name: "3D & Motion", extensions: ["glb", "svg", "png", "jpg"] },
    ]);
    if (files[0]) void loadAsset(files[0]);
  };

  return (
    <div className="flex flex-col h-full p-4 gap-3">
      <div className="flex items-center gap-2">
        <button
          onClick={() => void handleBrowse()}
          className="px-3 py-2 rounded-lg bg-studio-accent text-slate-950 text-xs font-semibold flex items-center gap-1.5 hover:bg-sky-300 shrink-0"
        >
          <FolderOpen className="w-3.5 h-3.5" /> Mở GLB / SVG / PNG
        </button>
        <input
          type="text"
          value={assetPath}
          onChange={(e) => setAssetPath(e.target.value)}
          placeholder="Dán đường dẫn cục bộ (VD: C:\Users\...\flange.glb)..."
          className="flex-1 px-3 py-2 rounded-lg bg-studio-card border border-studio-border text-xs text-slate-100 outline-none focus:border-studio-accent"
        />
        <button
          onClick={() => void loadAsset(assetPath)}
          className="px-3 py-2 rounded-lg bg-studio-card border border-studio-border text-xs font-semibold hover:border-studio-accent"
        >
          Nạp
        </button>
      </div>
      <div className="text-[11px] text-slate-400 truncate">{status}</div>

      <div className="flex-1 rounded-xl border border-studio-border overflow-hidden checkerboard relative flex items-center justify-center">
        {mode === "glb" && <div ref={mountRef} className="w-full h-full" />}
        {mode === "svg" && (
          <div className="w-full h-full flex items-center justify-center p-4" dangerouslySetInnerHTML={{ __html: svgMarkup }} />
        )}
        {mode === "image" && assetPath && (
          <img src={localFileUrl(assetPath)} alt="Preview" className="max-w-[96%] max-h-[96%] object-contain rounded" />
        )}
      </div>
    </div>
  );
};
