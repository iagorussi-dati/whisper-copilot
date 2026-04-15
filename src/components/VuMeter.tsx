import type { StatusPayload } from "../types";

interface VuMeterProps {
  level: number;
  label: string;
  status: StatusPayload["mic"];
}

const STATUS_COLORS: Record<StatusPayload["mic"], string> = {
  ok: "bg-green-400",
  silent: "bg-amber-400",
  error: "bg-red-400",
};

const STATUS_BG: Record<StatusPayload["mic"], string> = {
  ok: "bg-green-400/20",
  silent: "bg-amber-400/20",
  error: "bg-red-400/20",
};

export function VuMeter({ level, label, status }: VuMeterProps) {
  const clamped = Math.max(0, Math.min(1, level));

  return (
    <div className="flex items-center gap-2">
      <span className="text-xs text-slate-400 w-16 truncate">{label}</span>
      <div className={`relative w-[120px] h-2 rounded-full ${STATUS_BG[status]}`}>
        <div
          className={`absolute inset-y-0 left-0 rounded-full ${STATUS_COLORS[status]}`}
          style={{
            width: `${clamped * 100}%`,
            transition: "width 100ms ease-out",
          }}
        />
      </div>
    </div>
  );
}
