function normalizeCountryCode(value) {
  return String(value ?? "")
    .replace(/[^0-9]/g, "")
    .replace(/^0+/, "");
}

// Country code selector options, e.g. ["+86", "+852"]. The admin setting is a
// pipe separated entry list; when it is empty the default country code is the
// only allowed prefix (matching the server-side rule).
export function phonePrefixOptions(settings) {
  const configured = String(settings.sms_allowed_phone_prefixes ?? "")
    .split(/[|,]/)
    .map(normalizeCountryCode)
    .filter(Boolean);
  const codes = configured.length
    ? configured
    : [normalizeCountryCode(settings.sms_default_country_code)];

  const prefixes = [];
  for (const code of codes) {
    if (code) {
      const prefix = `+${code}`;
      if (!prefixes.includes(prefix)) {
        prefixes.push(prefix);
      }
    }
  }
  return prefixes;
}

export function defaultPhonePrefix(settings) {
  const options = phonePrefixOptions(settings);
  const preferred = `+${normalizeCountryCode(settings.sms_default_country_code)}`;
  return options.includes(preferred) ? preferred : options[0];
}
