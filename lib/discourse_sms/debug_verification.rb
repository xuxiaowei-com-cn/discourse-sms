# frozen_string_literal: true

require "digest"
require "securerandom"

module ::DiscourseSms
  # Debug escape hatch for development and staging sites.
  #
  # When a configured username or phone number requests an SMS code, the
  # external provider is skipped: a random code is generated, written to the
  # Rails log, and stored in Redis. Verification compares the entered code
  # with the Redis value instead of calling the provider.
  #
  # This makes the whole phone verification flow testable without a real SMS
  # gateway. Keep both lists empty in production.
  module DebugVerification
    CODE_LENGTH = 6
    CODE_RANGE = 10**CODE_LENGTH
    REDIS_KEY_PREFIX = "discourse-sms:debug-code:"

    module_function

    def target?(phone:, user: nil)
      return false if !SiteSetting.sms_enabled

      phone_target?(phone) || user_target?(user)
    end

    def phone_target?(phone)
      normalized =
        PhoneNumber.normalize(phone, default_country_code: SiteSetting.sms_default_country_code)
      return false if normalized.blank?

      configured_phone_numbers.include?(normalized)
    end

    def user_target?(user)
      return false if user.nil?

      username = (user.username_lower.presence || user.username).to_s.downcase
      return false if username.blank?

      configured_usernames.include?(username)
    end

    def issue_code(phone:, user: nil, ttl:)
      code = format("%0#{CODE_LENGTH}d", SecureRandom.random_number(CODE_RANGE))
      Discourse.redis.setex(redis_key(phone), [ttl.to_i, 1].max, code)

      recipient = user.present? ? "user #{user.username}" : "registration"
      Rails.logger.warn("[discourse-sms] debug SMS code for #{phone} (#{recipient}): #{code}")

      code
    end

    def verify_code(phone:, code:)
      code = code.to_s
      stored = Discourse.redis.get(redis_key(phone)).to_s
      return false if stored.blank? || stored.bytesize != code.bytesize
      return false if !ActiveSupport::SecurityUtils.secure_compare(stored, code)

      # Codes are single use; the database challenge still owns expiry and
      # attempt accounting.
      Discourse.redis.del(redis_key(phone))
      true
    end

    def redis_key(phone)
      "#{REDIS_KEY_PREFIX}#{Digest::SHA256.hexdigest(phone.to_s)}"
    end

    def configured_phone_numbers
      entries(SiteSetting.sms_debug_phone_numbers).filter_map do |value|
        PhoneNumber.normalize(value, default_country_code: SiteSetting.sms_default_country_code)
      end
    end

    def configured_usernames
      entries(SiteSetting.sms_debug_usernames).map(&:downcase)
    end

    def entries(raw)
      raw.to_s.split(/[|,]/).filter_map { |value| value.strip.presence }
    end
  end
end
