import { useEffect, useRef, useState } from "react";

interface ErrorToastProps {
  message: string;
  action?: string;
  onDismiss: () => void;
}

export function ErrorToast({ message, action, onDismiss }: ErrorToastProps) {
  const [visible, setVisible] = useState(false);
  const timerRef = useRef<ReturnType<typeof setTimeout> | null>(null);

  useEffect(() => {
    requestAnimationFrame(() => setVisible(true));
    timerRef.current = setTimeout(onDismiss, 10000);
    return () => {
      if (timerRef.current) clearTimeout(timerRef.current);
    };
  }, [onDismiss]);

  return (
    <div
      className={`fixed top-0 left-0 right-0 z-50 transition-transform duration-300 ${visible ? "translate-y-0" : "-translate-y-full"}`}
    >
      <div className={`mx-auto max-w-md px-4 py-3 ${action ? "bg-amber-500/90" : "bg-red-500/90"} backdrop-blur rounded-b-lg shadow-lg`}>
        <div className="flex items-start justify-between gap-3">
          <div className="flex-1 min-w-0">
            <p className="text-sm text-white font-medium">{message}</p>
            {action && (
              <code
                className="mt-1 block text-xs text-white/80 bg-black/20 px-2 py-1 rounded cursor-pointer select-all"
                onClick={() => navigator.clipboard.writeText(action)}
                title="Clique para copiar"
              >
                {action}
              </code>
            )}
          </div>
          <button
            onClick={onDismiss}
            className="text-white/70 hover:text-white text-lg leading-none shrink-0"
          >
            ×
          </button>
        </div>
      </div>
    </div>
  );
}
