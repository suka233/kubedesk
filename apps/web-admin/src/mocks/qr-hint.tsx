import { Smartphone } from "lucide-react";
import { useT } from "../i18n";
import { Button } from "../ui/button";
import { approvePendingQrLogins } from "./handlers";

/** Development-only stand-in for the phone. Lazy-loaded so it never ships. */
export default function QrDemoHint() {
  const t = useT();
  return (
    <div className="flex flex-wrap items-center justify-between gap-2 rounded-md bg-accent-soft px-3 py-2 text-[13px] text-accent-text">
      <span className="flex items-center gap-2">
        <Smartphone className="size-4 shrink-0" aria-hidden />
        {t("auth.qr.demo.hint")}
      </span>
      <Button size="sm" onClick={approvePendingQrLogins}>
        {t("auth.qr.demo.approve")}
      </Button>
    </div>
  );
}
