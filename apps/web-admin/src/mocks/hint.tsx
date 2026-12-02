import { Info } from "lucide-react";
import { useT } from "../i18n";
import { DEMO_ACCOUNT } from "./demo-account";

/** Development-only reminder of the seeded account. Lazy-loaded so it never ships. */
export default function DemoHint() {
  const t = useT();
  return (
    <p className="flex items-start gap-2 rounded-md bg-accent-soft px-3 py-2 text-[13px] text-accent-text">
      <Info className="mt-0.5 size-4 shrink-0" aria-hidden />
      <span>
        {t("auth.demo.hint", {
          username: DEMO_ACCOUNT.username,
          password: DEMO_ACCOUNT.password,
          code: DEMO_ACCOUNT.totp,
        })}
      </span>
    </p>
  );
}
