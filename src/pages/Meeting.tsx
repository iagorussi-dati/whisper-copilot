import { useState, useEffect, useCallback } from "react";
import { invoke } from "@tauri-apps/api/core";
import { listen } from "@tauri-apps/api/event";
import { useTimer } from "../hooks/useTimer";
import { useAudio } from "../hooks/useAudio";
import { useLLM } from "../hooks/useLLM";
import { useConfig } from "../hooks/useConfig";
import { StatusBar } from "../components/StatusBar";
import { TranscriptPanel } from "../components/TranscriptPanel";
import { SuggestionsPanel } from "../components/SuggestionsPanel";
import type { TranscriptEntry } from "../types";

interface MeetingProps {
  onStop: (transcript: TranscriptEntry[], suggestions: string[]) => void;
}

export default function Meeting({ onStop }: MeetingProps) {
  const [entries, setEntries] = useState<TranscriptEntry[]>([]);
  const { formatted, isRunning, start, stop: stopTimer } = useTimer();
  const { micLevel, monitorLevel, micStatus, monitorStatus } = useAudio();
  const { suggestions, isAnalyzing, roles } = useLLM();
  const { config } = useConfig();

  const handleStop = useCallback(async () => {
    stopTimer();
    try {
      await invoke("stop_meeting");
    } finally {
      onStop(entries, suggestions);
    }
  }, [stopTimer, onStop, entries, suggestions]);

  useEffect(() => {
    if (!config) return;

    invoke("start_meeting", { config });
    start();

    const unlistenTranscript = listen<TranscriptEntry & { turnId?: number; isFinal?: boolean }>("transcript", (e) => {
      const { turnId, isFinal, ...entry } = e.payload;
      if (turnId !== undefined) {
        setEntries((prev) => {
          const idx = prev.findIndex((p) => (p as any)._turnId === turnId);
          const tagged = { ...entry, _turnId: turnId } as any;
          if (idx >= 0) {
            const next = [...prev];
            next[idx] = tagged;
            return next;
          }
          return [...prev, tagged];
        });
      } else {
        setEntries((prev) => [...prev, entry]);
      }
    });

    // When Claude identifies speakers, rename all previous entries
    const unlistenSpeakerMap = listen<Record<string, string>>("speaker_map", (e) => {
      const map = e.payload;
      setEntries((prev) => prev.map((entry) => {
        const resolved = map[entry.speaker];
        return resolved ? { ...entry, speaker: resolved } : entry;
      }));
    });

    return () => {
      unlistenTranscript.then((fn) => fn());
      unlistenSpeakerMap.then((fn) => fn());
    };
  }, [config, start]);

  useEffect(() => {
    const handleKey = (e: KeyboardEvent) => {
      if (e.ctrlKey && e.shiftKey && e.key === "S") {
        e.preventDefault();
        handleStop();
      }
    };
    window.addEventListener("keydown", handleKey);
    return () => window.removeEventListener("keydown", handleKey);
  }, [handleStop]);

  return (
    <div className="flex flex-col h-screen">
      <StatusBar
        isRecording={isRunning}
        elapsed={formatted}
        micLevel={micLevel}
        monitorLevel={monitorLevel}
        micStatus={micStatus}
        monitorStatus={monitorStatus}
        onStop={handleStop}
      />
      <TranscriptPanel entries={entries} />
      <div className="h-[30%] shrink-0">
        <SuggestionsPanel
          suggestions={suggestions}
          isAnalyzing={isAnalyzing}
          roles={roles}
        />
      </div>
    </div>
  );
}
