import { useEffect, useRef } from "react";
import type { TranscriptEntry } from "../types";

interface TranscriptPanelProps {
  entries: TranscriptEntry[];
}

export function TranscriptPanel({ entries }: TranscriptPanelProps) {
  const bottomRef = useRef<HTMLDivElement>(null);
  const containerRef = useRef<HTMLDivElement>(null);
  const userScrolledRef = useRef(false);

  const handleScroll = () => {
    const el = containerRef.current;
    if (!el) return;
    const atBottom = el.scrollHeight - el.scrollTop - el.clientHeight < 40;
    userScrolledRef.current = !atBottom;
  };

  useEffect(() => {
    if (!userScrolledRef.current) {
      bottomRef.current?.scrollIntoView({ behavior: "smooth" });
    }
  }, [entries.length]);

  const formatTime = (ts: number) => {
    const d = new Date(ts);
    return d.toLocaleTimeString("pt-BR", { hour: "2-digit", minute: "2-digit", second: "2-digit" });
  };

  return (
    <div
      ref={containerRef}
      onScroll={handleScroll}
      className="flex-1 overflow-y-auto px-4 py-2 space-y-1"
    >
      {entries.length === 0 && (
        <p className="text-sm text-slate-500 text-center mt-8">Aguardando transcrição...</p>
      )}
      {entries.map((e, i) => (
        <div key={i} className="flex gap-2 text-sm leading-relaxed">
          <span className="text-xs text-slate-600 mt-0.5 shrink-0 w-16 font-mono">
            {formatTime(e.timestamp)}
          </span>
          <span
            className={`font-medium shrink-0 ${
              e.speaker === "EU" ? "text-green-400" : "text-blue-400"
            }`}
          >
            [{e.speaker}]
          </span>
          <span className="text-slate-200">{e.text}</span>
        </div>
      ))}
      <div ref={bottomRef} />
    </div>
  );
}
