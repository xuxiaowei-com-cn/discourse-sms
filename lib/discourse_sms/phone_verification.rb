# frozen_string_literal: true

module ::DiscourseSms
  # Decides whether an account is required to bind a phone number. Staff and
  # explicitly configured groups/usernames can be exempted, as can automated
  # accounts that cannot complete an SMS challenge.
  module PhoneVerification
    module_function

    def required_for?(user)
      return false if user.nil?
      return false if !SiteSetting.sms_enabled
      if !SiteSetting.sms_require_phone_binding && !SiteSetting.sms_force_phone_binding_redirect
        return false
      end
      return false if exempt?(user)

      !PhoneBinding.verified?(user)
    end

    def exempt?(user)
      return true if user.is_system_user? || user.bot? || user.staged?
      return true if skip_group?(user)
      return true if skip_username?(user)

      false
    end

    def skip_group?(user)
      group_ids = SiteSetting.sms_skip_phone_binding_groups_map
      group_ids.present? && user.in_any_groups?(group_ids)
    end

    # The setting is an entry list, stored pipe separated. Values saved by
    # earlier releases used commas, so keep accepting both separators.
    def skip_username?(user)
      usernames =
        SiteSetting
          .sms_skip_phone_binding_usernames
          .to_s
          .split(/[|,]/)
          .filter_map { |name| name.strip.downcase.presence }

      usernames.include?(user.username_lower)
    end
  end
end
