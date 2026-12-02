/** Declares one domain's messages. Both languages must define exactly the same keys. */
export function defineMessages<K extends string>(messages: {
  en: Record<K, string>;
  zh: Record<K, string>;
}) {
  return messages;
}
