import { RotateCcw, ShieldAlert } from '@shared/icons'
import Card from '@shared/components/Card'
import { safeErrorMessage } from '@shared/lib/safeError'

/**
 * What a page renders instead of its content when its ErrorBoundary catches.
 *
 * Sized to sit INSIDE the dashboard shell, so the sidebar and top bar survive
 * the crash — on a phone the drawer is the only navigation there is, and a
 * full-bleed error screen would leave the user with a dead end and the back
 * button. `min-h-11` on the retry control because this is the one thing on
 * screen worth tapping and it is frequently the first thing a thumb reaches for.
 */
export default function PageErrorFallback({ error, reset, title = 'This page failed to load.' }) {
  return (
    <Card className="flex flex-col items-center justify-center gap-3 px-4 py-14 text-center">
      <span className="flex h-11 w-11 items-center justify-center rounded-lg bg-danger/10 text-danger">
        <ShieldAlert size="md" />
      </span>
      <div>
        <p className="text-body font-semibold text-text-primary">{title}</p>
        {/* A written sentence, never the thrown object: see
            @shared/lib/safeError. `title` already says what failed, so the
            unknown case adds nothing and is left out entirely. */}
        {safeErrorMessage(error, '') ? (
          <p className="mx-auto mt-1 max-w-sm break-words text-small leading-relaxed text-text-secondary">
            {safeErrorMessage(error, '')}
          </p>
        ) : null}
      </div>
      {reset ? (
        <button type="button" onClick={reset} className="btn btn-sm btn-outline min-h-11 px-4">
          <RotateCcw size="sm" />
          Try again
        </button>
      ) : null}
    </Card>
  )
}
