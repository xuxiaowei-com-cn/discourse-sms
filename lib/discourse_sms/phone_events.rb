# frozen_string_literal: true

module ::DiscourseSms
  # Emits the core :user_updated event after a phone binding is verified so
  # existing user webhooks (X-Discourse-Event-Type: user,
  # X-Discourse-Event: user_updated) and other subscribers receive the change.
  module PhoneEvents
    THREAD_KEY = :discourse_sms_phone_event

    module_function

    def source_for(previous_phone, current_phone)
      return "bind" if previous_phone.blank?
      return "reverify" if previous_phone == current_phone

      "change"
    end

    def verified(user, source:, previous_phone: nil)
      return if user.nil?

      previous_context = Thread.current[THREAD_KEY]

      begin
        Thread.current[THREAD_KEY] = { source: source.to_s, previous_phone: previous_phone }
        DiscourseEvent.trigger(:user_updated, user, %w[sms_phone])
      rescue StandardError => e
        Rails.logger.error(
          "[discourse-sms] failed to emit user_updated for user #{user&.id}: #{e.class}: #{e.message}",
        )
      ensure
        Thread.current[THREAD_KEY] = previous_context
      end
    end

    def current
      Thread.current[THREAD_KEY]
    end
  end
end
