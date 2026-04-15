import type { StatusPayload } from "../types";
import { RecordingIndicator } from "./RecordingIndicator";
import { VuMeter } from "./VuMeter";

interface StatusBarProps {
  isRecording: boolean;
  elapsed: string;
  micLevel: number;
  monitorLevel: number;
  micStatus: StatusPayload["mic"];
  monitorStatus: StatusPayload["monitor"];
  onStop: () => void;
}

export function StatusBar({
  isRecording,
  elapsed,
  micLevel,
  monitorLevel,
  micStatus,
  monitorStatus,
  onStop,
}: StatusBarProps) {
  return (
    <div className="flex items-center justify-between gap-4 px-4 py-2 bg-[#1e293b] border-b border-slate-700">
      <div className="flex items-center gap-4">
        <RecordingIndicator isRecording={isRecording} />
        <span className="text-sm font-mono text-slate-300">{elapsed}</span>
      </div>

      <div className="flex items-center gap-4">
        <VuMeter level={micLevel} label="Mic" status={micStatus} />
        <VuMeter level={monitorLevel} label="Monitor" status={monitorStatus} />
      </div>

      <button
        onClick={onStop}
        className="px-3 py-1.5 text-sm font-medium text-red-400 border border-red-400/50 rounded hover:bg-red-400/10 transition-colors"
      >
        Encerrar
      </button>
    </div>
  );
}
