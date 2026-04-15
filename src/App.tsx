import { useState, useEffect, useCallback } from "react";
import { listen } from "@tauri-apps/api/event";
import Setup from "./pages/Setup";
import Meeting from "./pages/Meeting";
import Summary from "./pages/Summary";
import { ErrorToast } from "./components/ErrorToast";
import type { TranscriptEntry, ErrorPayload } from "./types";

type Page = "setup" | "meeting" | "summary";

const ERROR_MESSAGES: Record<string, { message: string; action?: string }> = {
  groq_auth: { message: "API key do Groq inválida. Verifique em Configurações." },
  groq_rate_limit: { message: "Limite do Groq atingido. Aguarde alguns segundos." },
  aws_expired: {
    message: "Sessão AWS expirada.",
    action: "aws sso login --sso-session IAM-Dati-Acc-iago",
  },
  bedrock_throttle: { message: "Muitas chamadas ao Claude. Aguardando..." },
  device_error: { message: "Dispositivo desconectado. Reconectando..." },
  network_error: { message: "Sem conexão. Transcrição pausada." },
};

interface ActiveError {
  id: number;
  message: string;
  action?: string;
}

let errorId = 0;

export default function App() {
  const [page, setPage] = useState<Page>("setup");
  const [meetingData, setMeetingData] = useState<{
    transcript: TranscriptEntry[];
    suggestions: string[];
  }>({ transcript: [], suggestions: [] });
  const [errors, setErrors] = useState<ActiveError[]>([]);

  const dismissError = useCallback((id: number) => {
    setErrors((prev) => prev.filter((e) => e.id !== id));
  }, []);

  useEffect(() => {
    const unlisten = listen<ErrorPayload>("error", (e) => {
      const mapped = ERROR_MESSAGES[e.payload.code];
      const id = ++errorId;
      setErrors((prev) => [
        ...prev,
        {
          id,
          message: mapped?.message ?? e.payload.message,
          action: mapped?.action ?? e.payload.action,
        },
      ]);
    });
    return () => { unlisten.then((fn) => fn()); };
  }, []);

  const handleMeetingStop = useCallback(
    (transcript: TranscriptEntry[], suggestions: string[]) => {
      setMeetingData({ transcript, suggestions });
      setPage("summary");
    },
    [],
  );

  const handleNewMeeting = useCallback(() => {
    setMeetingData({ transcript: [], suggestions: [] });
    setPage("setup");
  }, []);

  return (
    <>
      {errors.map((err) => (
        <ErrorToast
          key={err.id}
          message={err.message}
          action={err.action}
          onDismiss={() => dismissError(err.id)}
        />
      ))}
      {page === "setup" && <Setup onStart={() => setPage("meeting")} />}
      {page === "meeting" && <Meeting onStop={handleMeetingStop} />}
      {page === "summary" && (
        <Summary
          transcript={meetingData.transcript}
          suggestions={meetingData.suggestions}
          onNewMeeting={handleNewMeeting}
        />
      )}
    </>
  );
}
