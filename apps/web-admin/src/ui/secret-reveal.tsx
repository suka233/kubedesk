import { TriangleAlert } from "lucide-react";
import { useState } from "react";
import { useT } from "../i18n";
import { Button } from "./button";
import { CopyField } from "./copy";
import { Modal } from "./dialog";
import { Checkbox } from "./form";

/**
 * Shows a secret exactly once. The dialog cannot be dismissed by Escape or an outside click:
 * the user has to confirm they copied it first.
 */
export function SecretReveal({
  open,
  title,
  description,
  label,
  value,
  onDone,
}: {
  open: boolean;
  title: string;
  description: string;
  label: string;
  value: string;
  onDone: () => void;
}) {
  const t = useT();
  const [acknowledged, setAcknowledged] = useState(false);
  return (
    <Modal
      open={open}
      onOpenChange={() => undefined}
      dismissable={false}
      title={title}
      description={description}
      footer={
        <Button variant="primary" disabled={!acknowledged} onClick={onDone}>
          {t("secret.done")}
        </Button>
      }
    >
      <div className="flex flex-col gap-4">
        <p className="flex items-start gap-2 rounded-md border border-warning/30 bg-warning-soft px-3 py-2 text-[13px] text-warning">
          <TriangleAlert className="mt-0.5 size-4 shrink-0" aria-hidden />
          <span>{t("secret.warning")}</span>
        </p>
        <CopyField label={label} value={value} wrap />
        <Checkbox
          checked={acknowledged}
          onChange={setAcknowledged}
          label={t("secret.acknowledge")}
        />
      </div>
    </Modal>
  );
}
