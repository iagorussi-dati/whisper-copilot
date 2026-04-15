interface SuggestionsPanelProps {
  suggestions: string[];
  isAnalyzing: boolean;
  roles?: Record<string, string>;
}

export function SuggestionsPanel({ suggestions, isAnalyzing, roles }: SuggestionsPanelProps) {
  const hasRoles = roles && Object.keys(roles).length > 0;

  return (
    <div className="border-t border-slate-700 px-4 py-3 space-y-2 overflow-y-auto">
      {hasRoles && (
        <div className="flex gap-2 flex-wrap mb-1">
          {Object.entries(roles).map(([name, role]) => (
            <span
              key={name}
              className="text-xs bg-blue-400/15 text-blue-400 px-2 py-0.5 rounded"
            >
              {name}: {role}
            </span>
          ))}
        </div>
      )}

      {suggestions.length === 0 && !isAnalyzing && (
        <p className="text-sm text-slate-500">Sem sugestões ainda...</p>
      )}

      {suggestions.map((s, i) => {
        const isLatest = i === suggestions.length - 1;
        return (
          <div
            key={i}
            className="flex gap-2 text-sm"
            style={{ opacity: isLatest ? 1 : Math.max(0.3, 1 - (suggestions.length - 1 - i) * 0.2) }}
          >
            <span className="text-emerald-400 shrink-0">→</span>
            <span className="text-slate-200">{s}</span>
          </div>
        );
      })}

      {isAnalyzing && (
        <div className="flex items-center gap-2 text-sm text-slate-400">
          <span className="animate-spin h-3.5 w-3.5 border-2 border-slate-500 border-t-slate-300 rounded-full" />
          Claude analisando...
        </div>
      )}
    </div>
  );
}
