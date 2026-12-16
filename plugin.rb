# frozen_string_literal: true

# name: discourse-sms
# about: Verify and manage a user's phone number through an external SMS provider.
# version: 0.1.0
# authors: 徐晓伟
# url: https://cnb.cool/xuxiaowei.com.cn/discourse-sms
# required_version: 3.2.0

enabled_site_setting :sms_enabled

# Never write SMS codes or captcha tokens to request logs. Debug targets log
# their generated codes on purpose; see lib/discourse_sms/debug_verification.rb.
Rails.application.config.filter_parameters += %i[sms_phone sms_code captcha_token]

register_asset "stylesheets/common/sms-phone.scss"

module ::DiscourseSms
  PLUGIN_NAME = "discourse-sms"
end

require_relative "lib/discourse_sms/engine"

after_initialize do
  require_relative "app/models/discourse_sms/phone_binding"
  require_relative "app/models/discourse_sms/phone_history"
  require_relative "app/models/discourse_sms/registration_challenge"
  require_relative "app/models/discourse_sms/verification_challenge"
  require_relative "lib/discourse_sms/phone_verification"
  require_relative "lib/discourse_sms/phone_events"
  require_relative "lib/discourse_sms/debug_verification"
  require_relative "lib/discourse_sms/guardian_extension"
  require_relative "lib/discourse_sms/chat_creation_extension"
  require_relative "lib/discourse_sms/phone_binding_guard"
  require_relative "lib/discourse_sms/registration"
  require_relative "lib/discourse_sms/session_controller_extension"
  require_relative "lib/discourse_sms/users_controller_extension"

  reloadable_patch { Guardian.prepend(DiscourseSms::GuardianExtension) }
  reloadable_patch { ::UsersController.prepend(DiscourseSms::UsersControllerExtension) }
  # discourse-chat is bundled with Discourse. Guard the prepends so this plugin
  # still works on an installation where the chat plugin is absent.
  reloadable_patch do
    if defined?(::Chat::CreateMessage)
      ::Chat::CreateMessage.prepend(DiscourseSms::ChatCreationExtension)
    end
    if defined?(::Chat::CreateThread)
      ::Chat::CreateThread.prepend(DiscourseSms::ChatCreationExtension)
    end
  end
  # Return a specific `sms_phone_binding_required` error for the endpoints that
  # publish posts, private messages, and chat messages. The Guardian extension
  # above remains as a second line of defense.
  reloadable_patch do
    ::PostsController.prepend(DiscourseSms::PhoneBindingGuard)
    if defined?(::Chat::Api::ChannelMessagesController)
      ::Chat::Api::ChannelMessagesController.prepend(DiscourseSms::PhoneBindingGuard)
    end
    if defined?(::Chat::Api::ChannelThreadsController)
      ::Chat::Api::ChannelThreadsController.prepend(DiscourseSms::PhoneBindingGuard)
    end
  end
  reloadable_patch { ::SessionController.prepend(DiscourseSms::SessionControllerExtension) }

  add_to_serializer(
    :current_user,
    :sms_phone_verified,
    include_condition: -> { SiteSetting.sms_enabled },
  ) { DiscourseSms::PhoneBinding.exists?(user_id: object.id) }

  add_to_serializer(
    :current_user,
    :sms_phone_masked,
    include_condition: -> { SiteSetting.sms_enabled },
  ) { DiscourseSms::PhoneBinding.find_by(user_id: object.id)&.masked_phone }

  add_to_serializer(
    :current_user,
    :sms_phone_binding_required,
    include_condition: -> { SiteSetting.sms_enabled },
  ) { DiscourseSms::PhoneVerification.required_for?(object) }

  add_to_serializer(
    :admin_detailed_user,
    :sms_phone_verified,
    include_condition: -> { SiteSetting.sms_enabled },
  ) { DiscourseSms::PhoneBinding.exists?(user_id: object.id) }

  # User webhook payloads (user_updated, user_created, ...) include the bound
  # phone so external systems can sync it. The masked number is always sent;
  # the full E.164 number is opt-in because delivery records keep payloads.
  add_to_serializer(
    :web_hook_user,
    :sms_phone_masked,
    include_condition: -> { SiteSetting.sms_enabled },
  ) { DiscourseSms::PhoneBinding.find_by(user_id: object.id)&.masked_phone }

  add_to_serializer(
    :web_hook_user,
    :sms_phone_number,
    include_condition: -> do
      SiteSetting.sms_enabled && SiteSetting.sms_webhook_include_phone_number
    end,
  ) { DiscourseSms::PhoneBinding.find_by(user_id: object.id)&.phone_number }

  add_to_serializer(
    :web_hook_user,
    :sms_phone_verified_at,
    include_condition: -> { SiteSetting.sms_enabled },
  ) { DiscourseSms::PhoneBinding.find_by(user_id: object.id)&.verified_at&.iso8601 }

  # These two fields are only present on the user_updated event emitted by the
  # plugin, so subscribers can tell which change triggered it.
  add_to_serializer(
    :web_hook_user,
    :sms_phone_source,
    include_condition: -> { DiscourseSms::PhoneEvents.current.present? },
  ) { DiscourseSms::PhoneEvents.current&.dig(:source) }

  add_to_serializer(
    :web_hook_user,
    :sms_phone_previous_masked,
    include_condition: -> { DiscourseSms::PhoneEvents.current&.dig(:previous_phone).present? },
  ) { DiscourseSms::PhoneNumber.mask(DiscourseSms::PhoneEvents.current[:previous_phone]) }

  # The registration controller validates the one-time SMS token before the
  # account is created; this event finishes the binding for the new user.
  on(:user_created) { |user| DiscourseSms::Registration.complete!(user) }

  # All phone data is retained by default so administrators can keep an audit
  # trail. Enable sms_delete_phone_data_on_user_delete to remove bindings,
  # history, verification challenges, and the matching registration challenge
  # with the account.
  cleanup_phone_data = ->(user) do
    next if !SiteSetting.sms_delete_phone_data_on_user_delete

    phone_number = DiscourseSms::PhoneBinding.where(user_id: user.id).pick(:phone_number)
    DiscourseSms::PhoneBinding.where(user_id: user.id).delete_all
    DiscourseSms::PhoneHistory.where(user_id: user.id).delete_all
    DiscourseSms::VerificationChallenge.where(user_id: user.id).delete_all
    DiscourseSms::RegistrationChallenge.where(phone_number: phone_number).delete_all if phone_number
  end

  on(:user_destroyed) { |user| cleanup_phone_data.call(user) }
  on(:user_anonymized) { |user:, **| cleanup_phone_data.call(user) }
end
