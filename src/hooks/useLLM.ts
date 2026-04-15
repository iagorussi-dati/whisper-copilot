import { useState, useEffect } from "react";
import { listen } from "@tauri-apps/api/event";
import type { Suggestion, TranscriptEntry } from "../types";

export function useLLM() {
  const [suggestions, setSuggestions] = useState<string[]>([]);
  const [roles, setRoles] = useState<Record<string, string>>({});
  const [isAnalyzing, setIsAnalyzing] = useState(false);

  useEffect(() => {
    const transcriptPromise = listen<TranscriptEntry>("transcript", () => {
      setIsAnalyzing(true);
    });

    const llmPromise = listen<Suggestion>("llm_response", (e) => {
      setIsAnalyzing(false);
      if (e.payload.suggestions.length > 0) {
        setSuggestions((prev) => [...prev, ...e.payload.suggestions]);
      }
      if (Object.keys(e.payload.roles).length > 0) {
        setRoles((prev) => ({ ...prev, ...e.payload.roles }));
      }
    });

    return () => {
      transcriptPromise.then((fn) => fn());
      llmPromise.then((fn) => fn());
    };
  }, []);

  return { suggestions, isAnalyzing, roles };
}
