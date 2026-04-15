import { useState, useEffect } from "react";
import { invoke } from "@tauri-apps/api/core";
import { useConfig } from "../hooks/useConfig";
import { useAudio } from "../hooks/useAudio";
import { DeviceSelector } from "../components/DeviceSelector";
import type { AppConfig, TranscriptionProvider, DiarizationProvider, Participant } from "../types";

const DEFAULTS: AppConfig = {
  transcriptionProvider: "groq",
  diarizationProvider: "local",
  micDeviceId: "",
  monitorDeviceId: "",
  groqApiKey: "",
  deepgramApiKey: "",
  assemblyaiApiKey: "",
  awsProfile: "poc_iago",
  awsRegion: "us-east-1",
  whisperModel: "whisper-large-v3-turbo",
  claudeModel: "us.anthropic.claude-sonnet-4-20250514-v1:0",
  language: "pt",
  chunkSeconds: 120,
  diarizationThreshold: 0.5,
  myName: "",
  participants: [],
};

const PROVIDERS: { id: TranscriptionProvider; label: string; keyField: keyof AppConfig }[] = [
  { id: "deepgram", label: "Deepgram Nova-3", keyField: "deepgramApiKey" },
  { id: "assemblyai", label: "AssemblyAI", keyField: "assemblyaiApiKey" },
  { id: "groq", label: "Groq Whisper", keyField: "groqApiKey" },
];

const DIAR_OPTIONS: { id: DiarizationProvider; label: string }[] = [
  { id: "local", label: "Ativado" },
  { id: "none", label: "Desativado" },
];

type Tab = "admin" | "client";
type TestState = "idle" | "testing" | "ok" | "fail";

interface SetupProps {
  onStart: () => void;
}

export default function Setup({ onStart }: SetupProps) {
  const { config: saved, loading, saveConfig } = useConfig();
  const { devices, listDevices, testDevice } = useAudio();

  const [tab, setTab] = useState<Tab>("admin");
  const [form, setForm] = useState<AppConfig>(DEFAULTS);
  const [micTest, setMicTest] = useState<TestState>("idle");
  const [monitorTest, setMonitorTest] = useState<TestState>("idle");
  const [awsValid, setAwsValid] = useState<TestState>("idle");
  const [awsInfo, setAwsInfo] = useState("");

  useEffect(() => { listDevices(); }, [listDevices]);
  useEffect(() => { if (saved) setForm(saved); }, [saved]);

  const set = <K extends keyof AppConfig>(key: K, val: AppConfig[K]) =>
    setForm((f) => ({ ...f, [key]: val }));

  const handleTestMic = async () => {
    setMicTest("testing");
    try {
      const level = await testDevice(form.micDeviceId, "input");
      setMicTest(level > 0.001 ? "ok" : "fail");
    } catch { setMicTest("fail"); }
  };

  const handleTestMonitor = async () => {
    setMonitorTest("testing");
    try {
      const level = await testDevice(form.monitorDeviceId, "monitor");
      setMonitorTest(level > 0.001 ? "ok" : "fail");
    } catch { setMonitorTest("fail"); }
  };

  const handleValidateAws = async () => {
    setAwsValid("testing");
    setAwsInfo("");
    try {
      const info = await invoke<string>("validate_aws", { profile: form.awsProfile, region: form.awsRegion });
      setAwsValid("ok");
      setAwsInfo(info);
    } catch (e) { setAwsValid("fail"); setAwsInfo(String(e)); }
  };

  const addParticipant = () => set("participants", [...form.participants, { name: "", role: "" }]);
  const removeParticipant = (i: number) => set("participants", form.participants.filter((_, idx) => idx !== i));
  const updateParticipant = (i: number, field: keyof Participant, val: string) => {
    const updated = [...form.participants];
    updated[i] = { ...updated[i], [field]: val };
    set("participants", updated);
  };

  const inputDevices = devices.filter((d) => d.deviceType === "input");
  const monitorDevices = devices.filter((d) => d.deviceType === "output" || d.deviceType === "monitor");

  const currentProvider = PROVIDERS.find((p) => p.id === form.transcriptionProvider);
  const providerKeyValue = currentProvider ? (form as any)[currentProvider.keyField] : "";
  const hasProviderKey = tab === "admin" || !!providerKeyValue;
  const canStart = form.micDeviceId && hasProviderKey && awsValid === "ok";

  const handleStart = async () => {
    await saveConfig(form);
    onStart();
  };

  if (loading) {
    return <div className="flex items-center justify-center h-screen text-slate-400">Carregando...</div>;
  }

  return (
    <div className="max-w-lg mx-auto py-6 px-6 space-y-6">
      <h1 className="text-xl font-semibold text-slate-100">Whisper Copilot</h1>

      {/* Tab selector */}
      <div className="flex gap-1 bg-slate-800 rounded p-1">
        {(["admin", "client"] as Tab[]).map((t) => (
          <button key={t} onClick={() => setTab(t)}
            className={`flex-1 py-2 text-sm rounded transition-colors ${tab === t ? "bg-slate-700 text-slate-100" : "text-slate-400 hover:text-slate-300"}`}>
            {t === "admin" ? "🔧 Admin" : "👤 Cliente"}
          </button>
        ))}
      </div>

      {tab === "admin" && <p className="text-xs text-slate-500">Usa as API keys do .env automaticamente.</p>}

      {/* Provider selector */}
      <section className="space-y-3">
        <h2 className="text-sm font-medium text-slate-400 uppercase tracking-wide">Transcrição</h2>
        <div className="flex gap-2">
          {PROVIDERS.map((p) => (
            <button key={p.id} onClick={() => set("transcriptionProvider", p.id)}
              className={`flex-1 py-2 text-xs rounded border transition-colors ${
                form.transcriptionProvider === p.id
                  ? "border-emerald-500 bg-emerald-500/10 text-emerald-400"
                  : "border-slate-700 text-slate-400 hover:border-slate-500"
              }`}>{p.label}</button>
          ))}
        </div>
        {tab === "client" && currentProvider && (
          <div className="space-y-1">
            <label className="text-sm text-slate-400">{currentProvider.label} API Key</label>
            <input type="password" value={providerKeyValue}
              onChange={(e) => set(currentProvider.keyField as any, e.target.value)}
              placeholder="Cole sua API key aqui"
              className="w-full bg-slate-800 border border-slate-700 rounded px-3 py-2 text-sm text-slate-100 outline-none focus:border-slate-500" />
          </div>
        )}
        {form.transcriptionProvider === "groq" && (
          <p className="text-xs text-amber-400">⚠️ Groq: limite de 20 req/min. Chunk recomendado: 10s+</p>
        )}
      </section>

      {/* Diarization selector */}
      <section className="space-y-3">
        <h2 className="text-sm font-medium text-slate-400 uppercase tracking-wide">Diarização (quem falou)</h2>
        <div className="flex gap-2">
          {DIAR_OPTIONS.map((d) => (
            <button key={d.id} onClick={() => set("diarizationProvider", d.id)}
              className={`flex-1 py-2 text-xs rounded border transition-colors ${
                form.diarizationProvider === d.id
                  ? "border-violet-500 bg-violet-500/10 text-violet-400"
                  : "border-slate-700 text-slate-400 hover:border-slate-500"
              }`}>{d.label}</button>
          ))}
        </div>
        {form.diarizationProvider === "local" && (
          <div>
            <label className="text-sm text-slate-400">Sensibilidade: {form.diarizationThreshold.toFixed(2)}</label>
            <input type="range" min={0.15} max={0.5} step={0.05} value={form.diarizationThreshold}
              onChange={(e) => set("diarizationThreshold", Number(e.target.value))}
              className="w-full mt-1 accent-slate-400" />
            <p className="text-xs text-slate-500 mt-1">↓ agrupa mais vozes, ↑ separa mais vozes</p>
          </div>
        )}
      </section>

      {/* Audio devices */}
      <section className="space-y-3">
        <h2 className="text-sm font-medium text-slate-400 uppercase tracking-wide">Dispositivos de Áudio</h2>
        <DeviceSelector label="Microfone" devices={inputDevices} selectedId={form.micDeviceId}
          onChange={(id) => { set("micDeviceId", id); setMicTest("idle"); }}
          onTest={handleTestMic} testResult={micTest} />
        <DeviceSelector label="Autofalante" devices={monitorDevices} selectedId={form.monitorDeviceId}
          onChange={(id) => { set("monitorDeviceId", id); setMonitorTest("idle"); }}
          onTest={handleTestMonitor} testResult={monitorTest} />
      </section>

      {/* AWS / Bedrock */}
      <section className="space-y-3">
        <h2 className="text-sm font-medium text-slate-400 uppercase tracking-wide">Sugestões IA (Bedrock)</h2>
        {tab === "client" && (
          <div className="flex gap-3">
            <div className="flex-1">
              <label className="text-sm text-slate-400">AWS Profile</label>
              <input value={form.awsProfile} onChange={(e) => { set("awsProfile", e.target.value); setAwsValid("idle"); }}
                className="w-full mt-1 bg-slate-800 border border-slate-700 rounded px-3 py-2 text-sm text-slate-100 outline-none focus:border-slate-500" />
            </div>
            <div className="flex-1">
              <label className="text-sm text-slate-400">Region</label>
              <input value={form.awsRegion} onChange={(e) => { set("awsRegion", e.target.value); setAwsValid("idle"); }}
                className="w-full mt-1 bg-slate-800 border border-slate-700 rounded px-3 py-2 text-sm text-slate-100 outline-none focus:border-slate-500" />
            </div>
          </div>
        )}
        <div className="flex items-center gap-2">
          <button onClick={handleValidateAws}
            disabled={!form.awsProfile || !form.awsRegion || awsValid === "testing"}
            className="px-3 py-2 text-sm border border-slate-600 rounded text-slate-300 hover:bg-slate-700 disabled:opacity-40 transition-colors">
            Validar AWS
          </button>
          {awsValid !== "idle" && <span className="text-sm">{awsValid === "testing" ? "⏳" : awsValid === "ok" ? "✅" : "❌"}</span>}
          {awsInfo && <span className={`text-xs ${awsValid === "ok" ? "text-slate-400" : "text-red-400"}`}>{awsInfo}</span>}
        </div>
      </section>

      {/* Participants */}
      <section className="space-y-3">
        <h2 className="text-sm font-medium text-slate-400 uppercase tracking-wide">Participantes (opcional)</h2>
        <p className="text-xs text-slate-500">A IA identifica quem é quem com base nas falas. Nomes e descrições ajudam.</p>
        <div className="space-y-1">
          <label className="text-sm text-slate-400">Seu nome (microfone)</label>
          <input value={form.myName} onChange={(e) => set("myName", e.target.value)}
            placeholder="Ex: Iago"
            className="w-full bg-slate-800 border border-slate-700 rounded px-3 py-2 text-sm text-slate-100 outline-none focus:border-slate-500" />
        </div>
        {form.participants.map((p, i) => (
          <div key={i} className="flex gap-2 items-center">
            <input value={p.name} onChange={(e) => updateParticipant(i, "name", e.target.value)}
              placeholder="Nome" className="flex-1 bg-slate-800 border border-slate-700 rounded px-3 py-2 text-sm text-slate-100 outline-none focus:border-slate-500" />
            <input value={p.role} onChange={(e) => updateParticipant(i, "role", e.target.value)}
              placeholder="Descrição (opcional)" className="flex-1 bg-slate-800 border border-slate-700 rounded px-3 py-2 text-sm text-slate-100 outline-none focus:border-slate-500" />
            <button onClick={() => removeParticipant(i)} className="text-slate-500 hover:text-red-400 text-lg px-1">×</button>
          </div>
        ))}
        <button onClick={addParticipant}
          className="text-xs text-slate-400 hover:text-slate-300 border border-dashed border-slate-700 rounded px-3 py-2 w-full transition-colors">
          + Adicionar participante
        </button>
      </section>

      {/* Settings */}
      <section className="space-y-3">
        <h2 className="text-sm font-medium text-slate-400 uppercase tracking-wide">Configurações</h2>
        <div className="flex gap-3">
          <div className="w-28">
            <label className="text-sm text-slate-400">Idioma</label>
            <input value={form.language} onChange={(e) => set("language", e.target.value)}
              className="w-full mt-1 bg-slate-800 border border-slate-700 rounded px-3 py-2 text-sm text-slate-100 outline-none focus:border-slate-500" />
          </div>
          {form.transcriptionProvider === "groq" && (
            <div className="flex-1">
              <label className="text-sm text-slate-400">Chunk: {form.chunkSeconds}s</label>
              <input type="range" min={30} max={180} step={10} value={form.chunkSeconds}
                onChange={(e) => set("chunkSeconds", Number(e.target.value))}
                className="w-full mt-3 accent-slate-400" />
            </div>
          )}
        </div>
      </section>

      {/* Start */}
      <button onClick={handleStart} disabled={!canStart}
        className="w-full py-3 rounded font-medium text-sm transition-colors bg-emerald-500 text-white hover:bg-emerald-400 disabled:bg-slate-700 disabled:text-slate-500 disabled:cursor-not-allowed">
        Iniciar Reunião
      </button>
    </div>
  );
}
