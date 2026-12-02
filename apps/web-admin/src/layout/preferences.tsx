import { Monitor, Moon, Sun } from "lucide-react";
import type { ReactNode } from "react";
import { type ThemePreference, useTheme } from "../app/theme";
import { type Locale, useI18n } from "../i18n";
import { Segmented } from "../ui/form";

function IconLabel({ icon, text }: { icon: ReactNode; text: string }) {
  return (
    <>
      {icon}
      <span className="sr-only">{text}</span>
    </>
  );
}

export function ThemeSwitch() {
  const { t } = useI18n();
  const { preference, setPreference } = useTheme();
  return (
    <Segmented<ThemePreference>
      label={t("theme.label")}
      value={preference}
      onChange={setPreference}
      options={[
        {
          value: "system",
          label: (
            <IconLabel
              icon={<Monitor className="size-3.5" aria-hidden />}
              text={t("theme.system")}
            />
          ),
        },
        {
          value: "light",
          label: (
            <IconLabel icon={<Sun className="size-3.5" aria-hidden />} text={t("theme.light")} />
          ),
        },
        {
          value: "dark",
          label: (
            <IconLabel icon={<Moon className="size-3.5" aria-hidden />} text={t("theme.dark")} />
          ),
        },
      ]}
    />
  );
}

export function LanguageSwitch() {
  const { t, locale, setLocale } = useI18n();
  return (
    <Segmented<Locale>
      label={t("language.label")}
      value={locale}
      onChange={setLocale}
      options={[
        { value: "zh", label: t("language.zh") },
        { value: "en", label: t("language.en") },
      ]}
    />
  );
}
