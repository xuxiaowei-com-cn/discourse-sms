# frozen_string_literal: true

DiscourseSms::Engine.routes.draw do
  get "/status" => "sms#status"
  get "/users/:username/status" => "sms#user_status"
  # App 注册用：公开配置（Captcha 服务商 / site key、默认区号、注册开关），不含任何 secret。
  get "/config" => "sms#public_config"
  # App 验证码页：从论坛域名加载，避免 hCaptcha / reCAPTCHA 拒绝 file:// origin。
  get "/captcha" => "sms#captcha_page"
  post "/send_code" => "sms#send_code"
  post "/verify_code" => "sms#verify_code"
  post "/registration/send_code" => "sms#registration_send_code"
  post "/registration/verify_code" => "sms#registration_verify_code"
  # App 内 Apple 注册用：与上面两条注册接口同一套逻辑，但跳过 CSRF（App 没有浏览器会话），
  # 仍强制 Captcha + IP/手机号限流。
  post "/app/registration/send_code" => "sms#app_registration_send_code"
  post "/app/registration/verify_code" => "sms#app_registration_verify_code"
end

Discourse::Application.routes.draw { mount ::DiscourseSms::Engine, at: "sms" }
