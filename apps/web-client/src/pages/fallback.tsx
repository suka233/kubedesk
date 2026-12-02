import { Link } from "@tanstack/react-router";
import { AlertTriangle, Compass } from "lucide-react";
import { useT } from "../i18n";
import { Button } from "../ui/button";

function Centered({ children }: { children: React.ReactNode }) {
  return <div className="grid min-h-dvh place-items-center bg-bg p-6">{children}</div>;
}

export function NotFoundPage() {
  const t = useT();
  return (
    <Centered>
      <div className="flex max-w-sm flex-col items-center text-center">
        <span className="mb-3 grid size-11 place-items-center rounded-full bg-surface-2 text-faint">
          <Compass className="size-5" aria-hidden />
        </span>
        <h1 className="text-lg font-semibold">{t("notFound.title")}</h1>
        <p className="mt-1 text-sm text-muted">{t("notFound.body")}</p>
        <Link to="/" className="mt-5">
          <Button variant="primary">{t("failure.back")}</Button>
        </Link>
      </div>
    </Centered>
  );
}

/** Last-resort screen for a render error; the message itself stays in the console. */
export function CrashPage() {
  const t = useT();
  return (
    <Centered>
      <div role="alert" className="flex max-w-sm flex-col items-center text-center">
        <span className="mb-3 grid size-11 place-items-center rounded-full bg-danger-soft text-danger">
          <AlertTriangle className="size-5" aria-hidden />
        </span>
        <h1 className="text-lg font-semibold">{t("crash.title")}</h1>
        <p className="mt-1 text-sm text-muted">{t("crash.body")}</p>
        <Button variant="primary" className="mt-5" onClick={() => window.location.reload()}>
          {t("failure.reload")}
        </Button>
      </div>
    </Centered>
  );
}
