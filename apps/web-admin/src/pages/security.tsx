import { useQuery } from "@tanstack/react-query";
import { ShieldCheck } from "lucide-react";
import { type FormEvent, useEffect, useState } from "react";
import { useApi, useAuthActions, useCurrentUser } from "../app/context";
import { useDescribeError } from "../app/errors";
import { useI18n } from "../i18n";
import { Badge } from "../ui/badge";
import { Button } from "../ui/button";
import { CopyField } from "../ui/copy";
import { Modal } from "../ui/dialog";
import { Field, Input } from "../ui/form";
import { Card, CardBody, CardHeader, PageHeader } from "../ui/layout";
import { QrCode } from "../ui/qr-code";
import { FormError, Skeleton } from "../ui/states";
import { useToast } from "../ui/toast";

/** Settings of the signed-in administrator's own account. */
export function SecurityPage() {
  const { t } = useI18n();
  const user = useCurrentUser();
  const [setupOpen, setSetupOpen] = useState(false);
  const enabled = user?.totp_enabled === true;

  return (
    <>
      <PageHeader title={t("security.title")} description={t("security.description")} />
      <div className="grid grid-cols-[minmax(0,1fr)] gap-4 xl:grid-cols-[minmax(0,3fr)_minmax(0,2fr)]">
        <Card>
          <CardHeader
            title={t("security.twoStep.title")}
            description={t("security.twoStep.description")}
            actions={
              <Badge tone={enabled ? "success" : "warning"}>
                {enabled ? t("security.twoStep.on") : t("security.twoStep.off")}
              </Badge>
            }
          />
          <CardBody className="flex flex-col items-start gap-4">
            {enabled ? (
              <p className="flex items-start gap-2.5 text-sm text-muted">
                <ShieldCheck className="mt-0.5 size-4 shrink-0 text-success" aria-hidden />
                {t("security.twoStep.enabledNote")}
              </p>
            ) : (
              <Button variant="primary" onClick={() => setSetupOpen(true)}>
                {t("security.twoStep.enable")}
              </Button>
            )}
          </CardBody>
        </Card>
      </div>
      <TotpSetupDialog open={setupOpen} onOpenChange={setSetupOpen} />
    </>
  );
}

/** Bind an authenticator app: scan or type the key, then prove it works with one code. */
function TotpSetupDialog({
  open,
  onOpenChange,
}: {
  open: boolean;
  onOpenChange: (open: boolean) => void;
}) {
  const { t } = useI18n();
  const api = useApi();
  const auth = useAuthActions();
  const toast = useToast();
  const describe = useDescribeError();
  const [code, setCode] = useState("");
  const [pending, setPending] = useState(false);
  const [error, setError] = useState<string | null>(null);
  // Each opening gets its own key from the server; closing throws it away.
  const [round, setRound] = useState(0);

  const setup = useQuery({
    queryKey: ["totp-setup", round],
    queryFn: () => api.auth.totpSetup(),
    enabled: open,
    retry: false,
    staleTime: Number.POSITIVE_INFINITY,
    gcTime: 0,
  });

  useEffect(() => {
    if (!open) {
      setCode("");
      setError(null);
      setRound((n) => n + 1);
    }
  }, [open]);

  const submit = async (event: FormEvent) => {
    event.preventDefault();
    if (code.length !== 6 || pending) return;
    setPending(true);
    setError(null);
    try {
      await api.auth.totpEnable(code);
      await auth.reloadUser();
    } catch (e) {
      const rejected =
        typeof e === "object" &&
        e !== null &&
        "status" in e &&
        (e.status === 400 || e.status === 401 || e.status === 422);
      setError(rejected ? t("auth.error.invalidTotp") : describe(e));
      setCode("");
      setPending(false);
      return;
    }
    setPending(false);
    toast.success(t("security.setup.done"));
    onOpenChange(false);
  };

  return (
    <Modal
      open={open}
      onOpenChange={(next) => !pending && onOpenChange(next)}
      title={t("security.setup.title")}
      className="max-w-md"
    >
      <form onSubmit={submit} className="flex flex-col gap-5">
        <div className="flex flex-col gap-3">
          <p className="text-[13px] font-medium">1. {t("security.setup.step1")}</p>
          {setup.isPending ? (
            <>
              <span className="sr-only">{t("security.setup.loading")}</span>
              <Skeleton className="mx-auto size-44" />
            </>
          ) : setup.isError ? (
            <FormError message={describe(setup.error)} />
          ) : (
            <>
              <QrCode
                value={setup.data.otpauth_url}
                label={t("security.setup.qrLabel")}
                className="mx-auto size-44 rounded-md border border-line"
              />
              <div className="flex flex-col gap-1.5">
                <p className="text-xs text-muted">{t("security.setup.manual")}</p>
                <CopyField label={t("security.setup.manual")} value={setup.data.secret} wrap />
              </div>
            </>
          )}
        </div>
        <Field label={`2. ${t("security.setup.step2")}`}>
          {(control) => (
            <Input
              {...control}
              name="totp-enable"
              inputMode="numeric"
              autoComplete="one-time-code"
              pattern="[0-9]*"
              maxLength={6}
              placeholder="000000"
              className="h-11 text-center font-mono text-xl tracking-[0.5em]"
              value={code}
              disabled={!setup.isSuccess}
              onChange={(event) => setCode(event.target.value.replace(/\D/g, "").slice(0, 6))}
            />
          )}
        </Field>
        <FormError message={error} />
        <div className="flex justify-end gap-2">
          <Button onClick={() => onOpenChange(false)} disabled={pending}>
            {t("action.cancel")}
          </Button>
          <Button type="submit" variant="primary" loading={pending} disabled={code.length !== 6}>
            {t("security.setup.verify")}
          </Button>
        </div>
      </form>
    </Modal>
  );
}
