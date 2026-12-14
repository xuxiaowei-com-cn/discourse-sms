# frozen_string_literal: true

module ::DiscourseSms
  # Normalizes user supplied phone numbers to E.164. The plugin only stores
  # E.164 numbers so that changing the default country code later cannot
  # silently reinterpret a number that was already verified.
  module PhoneNumber
    DEFAULT_COUNTRY_CODE = "86"
    E164_REGEX = /\A[1-9]\d{7,14}\z/

    module_function

    def normalize(raw, default_country_code: DEFAULT_COUNTRY_CODE)
      value = raw.to_s.strip
      return nil if value.blank?

      value = value.gsub(%r{[\s\-()./]}, "")

      if value.start_with?("00")
        digits = value.delete_prefix("00")
        return nil unless digits.match?(/\A\d+\z/)
      elsif value.start_with?("+")
        digits = value.delete_prefix("+")
        return nil unless digits.match?(/\A\d+\z/)
      else
        digits = value
        return nil unless digits.match?(/\A\d+\z/)

        country_code = normalize_country_code(default_country_code)
        return nil if country_code.blank?

        digits = country_code + digits unless digits.start_with?(country_code)
      end

      return nil unless digits.match?(E164_REGEX)

      "+#{digits}"
    end

    # Allowed prefixes are configured as an entry list. Entries may be written
    # as +86, 86, or 0086; an empty list falls back to the default country code
    # so clearing the list never silently allows every country code.
    def allowed_prefixes(raw, default_country_code: DEFAULT_COUNTRY_CODE)
      codes =
        raw.to_s.split(/[|,]/).filter_map { |value| normalize_country_code(value) }
      return codes if codes.present?

      [normalize_country_code(default_country_code)].compact
    end

    def allowed_prefix?(phone, prefixes:, default_country_code: DEFAULT_COUNTRY_CODE)
      return false if phone.blank?

      digits = phone.to_s.delete_prefix("+")
      return false if !digits.match?(/\A\d+\z/)

      allowed_prefixes(prefixes, default_country_code: default_country_code).any? do |code|
        digits.start_with?(code)
      end
    end

    def normalize_country_code(value)
      value.to_s.gsub(/\D/, "").sub(/\A0+/, "").presence
    end

    def valid?(phone)
      phone.to_s.delete_prefix("+").match?(E164_REGEX) && phone.to_s.start_with?("+")
    end

    def mask(phone)
      return nil if phone.blank?

      digits = phone.to_s.delete_prefix("+")
      return phone if digits.length < 8

      "+#{digits[0, 4]}******#{digits[-2, 2]}"
    end
  end
end
