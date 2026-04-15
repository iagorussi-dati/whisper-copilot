import type { AudioDevice } from "../types";
import { useState, useEffect, useRef } from "react";
import { invoke } from "@tauri-apps/api/core";
import { listen } from "@tauri-apps/api/event";

interface DeviceSelectorProps {
  devices: AudioDevice[];
  selectedId: string;
  onChange: (id: string) => void;
  onTest: () => void;
  testResult: "idle" | "testing" | "ok" | "fail";
  label: string;
}

export function DeviceSelector({
  devices,
  selectedId,
  onChange,
  onTest,
  testResult,
  label,
}: DeviceSelectorProps) {
  const [level, setLevel] = useState(0);
  const [open, setOpen] = useState(false);
  const monitorRef = useRef("");
  const dropRef = useRef<HTMLDivElement>(null);

  // Close dropdown on outside click
  useEffect(() => {
    const handler = (e: MouseEvent) => {
      if (dropRef.current && !dropRef.current.contains(e.target as Node)) setOpen(false);
    };
    document.addEventListener("mousedown", handler);
    return () => document.removeEventListener("mousedown", handler);
  }, []);

  // Audio monitoring — ONLY depends on selectedId
  useEffect(() => {
    if (monitorRef.current) {
      invoke("stop_monitor", { deviceId: monitorRef.current }).catch(() => {});
      monitorRef.current = "";
    }
    setLevel(0);
    if (!selectedId) return;

    invoke("start_monitor", { deviceId: selectedId, deviceType: "input" }).catch(() => {});
    monitorRef.current = selectedId;

    const unlisten = listen<{ deviceId: string; level: number }>("audio_level", (e) => {
      if (e.payload.deviceId === selectedId) setLevel(e.payload.level);
    });

    return () => {
      if (monitorRef.current) {
        invoke("stop_monitor", { deviceId: monitorRef.current }).catch(() => {});
        monitorRef.current = "";
      }
      unlisten.then((fn) => fn());
    };
  }, [selectedId]); // NO devices dependency

  // Linear scale with floor removal for responsive VuMeter
  // Silence (<0.001) = 0%, speech/music range 0.001-0.3 maps to 5-95%
  const pct = level > 0.001
    ? Math.min(95, 5 + (level / 0.3) * 90)
    : level > 0.0005 ? 3 : 0;

  const selectedName = devices.find((d) => d.id === selectedId)?.name;

  return (
    <div className="space-y-2">
      <div className="flex items-center gap-3">
        <label className="text-sm text-slate-400 w-28 shrink-0">{label}</label>
        <div className="relative flex-1 min-w-0" ref={dropRef}>
          <button
            type="button"
            onClick={() => setOpen(!open)}
            className="w-full text-left bg-slate-800 border border-slate-700 rounded px-3 py-2 text-sm outline-none focus:border-slate-500 flex items-center justify-between gap-2"
          >
            <span className={`truncate ${selectedName ? "text-slate-100" : "text-slate-500"}`}>
              {selectedName || "Selecione..."}
            </span>
            <span className="text-slate-400 text-xs shrink-0">▾</span>
          </button>
          {open && (
            <div className="absolute z-50 mt-1 w-full bg-slate-800 border border-slate-600 rounded shadow-lg max-h-48 overflow-y-auto">
              <div
                onClick={() => { onChange(""); setOpen(false); }}
                className="px-3 py-2 text-sm text-slate-500 hover:bg-slate-700 cursor-pointer"
              >
                Nenhum
              </div>
              {devices.map((d) => (
                <div
                  key={d.id}
                  onClick={() => { onChange(d.id); setOpen(false); }}
                  className={`px-3 py-2 text-sm cursor-pointer truncate ${
                    d.id === selectedId
                      ? "bg-slate-700 text-emerald-400"
                      : "text-slate-200 hover:bg-slate-700"
                  }`}
                >
                  {d.name}
                </div>
              ))}
            </div>
          )}
        </div>
        <button
          onClick={onTest}
          disabled={!selectedId || testResult === "testing"}
          className="px-3 py-2 text-sm border border-slate-600 rounded text-slate-300 hover:bg-slate-700 disabled:opacity-40 shrink-0"
        >
          {testResult === "testing" ? "🎙️..." : "Testar"}
        </button>
        {testResult === "ok" && <span className="text-sm">✅</span>}
        {testResult === "fail" && <span className="text-sm">❌</span>}
      </div>
      {selectedId && (
        <div className="ml-28 pl-3">
          <div className="relative w-full h-2 rounded-full bg-slate-700/50 overflow-hidden">
            <div
              className={`absolute inset-y-0 left-0 rounded-full transition-[width] duration-[50ms] ${
                level > 0.003 ? "bg-green-400" : level > 0.0005 ? "bg-amber-400" : "bg-slate-600"
              }`}
              style={{ width: `${pct}%` }}
            />
          </div>
        </div>
      )}
    </div>
  );
}
