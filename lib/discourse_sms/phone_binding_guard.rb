# frozen_string_literal: true

module ::DiscourseSms
  # Returns a specific, localizable error instead of the generic 403 / 422 that
  # Discourse produces when a Guardian check fails.
  #
  # The app and the browser need to tell "you must bind a phone number" apart
  # from "you are silenced", "your key expired", or "the channel is closed".
  # The JSON carries both the human message (`errors[0]`) and a machine-readable
  # `error_type`, which clients use to open the phone binding page.
  module PhoneBindingGuard
    def create
      return if render_phone_binding_required!
      super
    end

    private

    def phone_binding_required_status
      :forbidden
    end

    def render_phone_binding_required!
      return false if current_user.nil?
      # 禁言 / 停用优先：让原来的 403 / 422 走 DiscourseApi 的受限状态探测，
      # 界面显示禁言到什么时候，而不是把原因说成「没绑手机号」。
      return false if current_user.silenced? || current_user.suspended?
      return false if !DiscourseSms::PhoneVerification.required_for?(current_user)

      render json: {
               errors: [I18n.t("sms.errors.phone_binding_required")],
               error: "sms.phone_binding_required",
               error_type: "sms_phone_binding_required",
             },
             status: phone_binding_required_status
      true
    end
  end

end
