import { useState, useEffect } from "react";
import { invoke } from "@tauri-apps/api/core";
import Markdown from "react-markdown";
import { save } from "@tauri-apps/plugin-dialog";
import { writeTextFile } from "@tauri-apps/plugin-fs";
import type { TranscriptEntry } from "../types";

interface SummaryProps {
  transcript: TranscriptEntry[];
  suggestions: string[];
  onNewMeeting: () => void;
}

export default function Summary({ transcript, suggestions, onNewMeeting }: SummaryProps) {
  const [markdown, setMarkdown] = useState("");
  const [loading, setLoading] = useState(true);
  const [saving, setSaving] = useState(false);

  useEffect(() => {
    const transcriptText = transcript
      .map((e) => `[${e.speaker}] ${e.text}`)
      .join("\n");

    invoke<string>("generate_summary", {
      transcript: transcriptText,
      suggestions,
    })
      .then(setMarkdown)
      .catch((err) => setMarkdown(`Erro ao gerar resumo: ${err}`))
      .finally(() => setLoading(false));
  }, [transcript, suggestions]);

  const handleSave = async () => {
    const path = await save({
      defaultPath: "resumo-reuniao.md",
      filters: [{ name: "Markdown", extensions: ["md"] }],
    });
    if (!path) return;
    setSaving(true);
    try {
      await writeTextFile(path, markdown);
    } finally {
      setSaving(false);
    }
  };

  return (
    <div className="flex flex-col h-screen">
      <div className="px-4 py-3 bg-[#1e293b] border-b border-slate-700">
        <h1 className="text-lg font-semibold text-slate-100">Resumo da Reunião</h1>
      </div>

      <div className="flex-1 overflow-y-auto px-6 py-4">
        {loading ? (
          <div className="flex items-center gap-2 text-slate-400 mt-8 justify-center">
            <span className="animate-spin h-4 w-4 border-2 border-slate-500 border-t-slate-300 rounded-full" />
            Gerando resumo...
          </div>
        ) : (
          <div className="prose prose-invert prose-sm max-w-none prose-headings:text-slate-100 prose-p:text-slate-300 prose-li:text-slate-300 prose-strong:text-slate-200">
            <Markdown>{markdown}</Markdown>
          </div>
        )}
      </div>

      <div className="flex gap-3 px-4 py-3 bg-[#1e293b] border-t border-slate-700">
        <button
          onClick={handleSave}
          disabled={loading || saving}
          className="flex-1 py-2 text-sm font-medium rounded border border-slate-600 text-slate-300 hover:bg-slate-700 disabled:opacity-40 transition-colors"
        >
          {saving ? "Salvando..." : "Salvar como .md"}
        </button>
        <button
          onClick={onNewMeeting}
          className="flex-1 py-2 text-sm font-medium rounded bg-emerald-500 text-white hover:bg-emerald-400 transition-colors"
        >
          Nova Reunião
        </button>
      </div>
    </div>
  );
}
