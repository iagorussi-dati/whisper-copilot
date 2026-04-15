export type TranscriptionProvider = "groq" | "deepgram" | "assemblyai";
export type DiarizationProvider = "local" | "none";

export interface AudioDevice {
  id: string;
  name: string;
  deviceType: "input" | "output" | "monitor";
}

export interface TranscriptEntry {
  speaker: string;
  text: string;
  timestamp: number;
}

export interface Suggestion {
  roles: Record<string, string>;
  suggestions: string[];
}

export interface Participant {
  name: string;
  role: string;
}

export interface AppConfig {
  transcriptionProvider: TranscriptionProvider;
  diarizationProvider: DiarizationProvider;
  micDeviceId: string;
  monitorDeviceId: string;
  groqApiKey: string;
  deepgramApiKey: string;
  assemblyaiApiKey: string;
  awsProfile: string;
  awsRegion: string;
  whisperModel: string;
  claudeModel: string;
  language: string;
  chunkSeconds: number;
  diarizationThreshold: number;
  myName: string;
  participants: Participant[];
}

export interface ErrorPayload {
  code: string;
  message: string;
  action?: string;
}

export interface StatusPayload {
  mic: "ok" | "silent" | "error";
  monitor: "ok" | "silent" | "error";
}

export interface AudioLevelPayload {
  source: "mic" | "monitor";
  level: number;
}
