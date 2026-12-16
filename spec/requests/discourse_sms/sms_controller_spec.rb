# frozen_string_literal: true

require "rails_helper"

RSpec.describe DiscourseSms::SmsController do
  fab!(:user)
  fab!(:other_user, :user)
  fab!(:admin)

  let(:send_url) { "https://sms.example.com/send" }
  let(:verify_url) { "https://sms.example.com/verify" }
  let(:phone) { "+8613800138000" }

  before do
    SiteSetting.sms_enabled = true
    SiteSetting.sms_require_captcha = true
    SiteSetting.sms_send_api_url = send_url
    SiteSetting.sms_verify_api_url = verify_url
    SiteSetting.sms_auth_token = "token"
    SiteSetting.sms_default_country_code = "86"
    SiteSetting.sms_code_ttl_minutes = 10
    SiteSetting.sms_resend_interval_seconds = 60
    SiteSetting.sms_max_sends_per_hour = 10
    SiteSetting.sms_max_verification_attempts = 5
    SiteSetting.sms_verify_success_json_path = ""
    SiteSetting.sms_verify_success_value = ""
    SiteSetting.sms_allow_phone_change = true

    allow(DiscourseSms::Captcha).to receive(:verify!).and_return(true)
    sign_in(user)
  end

  describe "#status" do
    it "reports an unbound account" do
      get "/sms/status.json"

      expect(response.status).to eq(200)
      expect(response.parsed_body).to include(
        "bound" => false,
        "masked_phone" => nil,
        "verified_at" => nil,
      )
    end

    it "reports a bound account with a masked phone number" do
      DiscourseSms::PhoneBinding.create!(
        user: user,
        phone_number: phone,
        verified_at: Time.zone.now,
      )

      get "/sms/status.json"

      expect(response.status).to eq(200)
      expect(response.parsed_body["bound"]).to eq(true)
      expect(response.parsed_body["masked_phone"]).to eq("+8613******00")
      expect(response.parsed_body["verified_at"]).to be_present
      expect(response.parsed_body).not_to have_key("phone_number")
    end
  end

  describe "#user_status" do
    before do
      DiscourseSms::PhoneBinding.create!(
        user: other_user,
        phone_number: "+8618300000001",
        verified_at: Time.zone.now,
      )
    end

    it "allows an admin to view another member's masked phone number" do
      sign_in(admin)

      get "/sms/users/#{other_user.username}/status.json"

      expect(response.status).to eq(200)
      expect(response.parsed_body["username"]).to eq(other_user.username)
      expect(response.parsed_body["masked_phone"]).to eq("+8618******01")
      expect(response.parsed_body).not_to have_key("phone_number")
    end

    it "rejects a non-admin member" do
      sign_in(user)

      get "/sms/users/#{other_user.username}/status.json"

      expect(response.status).to eq(403)
    end

    it "returns not found for an unknown username" do
      sign_in(admin)

      get "/sms/users/not-a-real-user/status.json"

      expect(response.status).to eq(404)
    end
  end

  describe "current user serializer" do
    it "exposes the verified state to the current user" do
      DiscourseSms::PhoneBinding.create!(
        user: user,
        phone_number: phone,
        verified_at: Time.zone.now,
      )

      get "/session/current.json"

      expect(response.status).to eq(200)
      expect(response.parsed_body.dig("current_user", "sms_phone_verified")).to eq(true)
      expect(response.parsed_body.dig("current_user", "sms_phone_masked")).to eq("+8613******00")
    end

    it "reports an unverified state" do
      get "/session/current.json"

      expect(response.status).to eq(200)
      expect(response.parsed_body.dig("current_user", "sms_phone_verified")).to eq(false)
      expect(response.parsed_body.dig("current_user", "sms_phone_masked")).to be_nil
    end
  end

  describe "#send_code" do
    before { stub_request(:post, send_url).to_return(status: 200, body: '{"ok":true}') }

    it "sends a code through the provider and stores a challenge" do
      post "/sms/send_code.json",
           params: {
             sms_phone: "13800138000",
             captcha_token: "captcha-token",
           },
           headers: {
             "ACCEPT" => "application/json",
           }

      expect(response.status).to eq(200)
      expect(response.parsed_body["success"]).to eq(true)
      expect(response.parsed_body["masked_phone"]).to eq("+8613******00")
      expect(response.parsed_body["resend_after"]).to eq(60)

      challenge = DiscourseSms::VerificationChallenge.find_by(user_id: user.id)
      expect(challenge.phone_number).to eq(phone)
      expect(challenge.expires_at).to be > Time.zone.now
    end

    it "skips the provider and stores a Redis code for a debug phone number" do
      SiteSetting.sms_debug_phone_numbers = "13800138000"

      post "/sms/send_code.json",
           params: {
             sms_phone: "13800138000",
             captcha_token: "captcha-token",
           },
           headers: {
             "ACCEPT" => "application/json",
           }

      expect(response.status).to eq(200)
      expect(response.parsed_body["success"]).to eq(true)
      expect(a_request(:post, send_url)).not_to have_been_made
      expect(Discourse.redis.get(DiscourseSms::DebugVerification.redis_key(phone))).to match(
        /\A\d{6}\z/,
      )
    end

    it "skips the provider and stores a Redis code for a debug username" do
      SiteSetting.sms_debug_usernames = user.username

      post "/sms/send_code.json",
           params: {
             sms_phone: "13800138000",
             captcha_token: "captcha-token",
           },
           headers: {
             "ACCEPT" => "application/json",
           }

      expect(response.status).to eq(200)
      expect(response.parsed_body["success"]).to eq(true)
      expect(a_request(:post, send_url)).not_to have_been_made
      expect(Discourse.redis.get(DiscourseSms::DebugVerification.redis_key(phone))).to be_present
    end

    it "can send a code without a captcha when the requirement is disabled" do
      SiteSetting.sms_require_captcha = false

      post "/sms/send_code.json",
           params: {
             sms_phone: "13800138000",
           },
           headers: {
             "ACCEPT" => "application/json",
           }

      expect(response.status).to eq(200)
      expect(response.parsed_body["success"]).to eq(true)
      expect(DiscourseSms::Captcha).not_to have_received(:verify!)
      expect(a_request(:post, send_url)).to have_been_made.once
    end

    it "requires a captcha token" do
      allow(DiscourseSms::Captcha).to receive(:verify!).and_raise(
        DiscourseSms::Captcha::VerificationFailed,
      )

      post "/sms/send_code.json",
           params: {
             sms_phone: "13800138000",
             captcha_token: "",
           },
           headers: {
             "ACCEPT" => "application/json",
           }

      expect(response.status).to eq(422)
      expect(response.parsed_body["errors"].first).to eq(I18n.t("sms.errors.captcha_failed"))
      expect(DiscourseSms::VerificationChallenge.count).to eq(0)
      expect(a_request(:post, send_url)).not_to have_been_made
    end

    it "refuses to send when captcha is not configured" do
      allow(DiscourseSms::Captcha).to receive(:verify!).and_raise(
        DiscourseSms::Captcha::NotConfigured,
      )

      post "/sms/send_code.json",
           params: {
             sms_phone: "13800138000",
             captcha_token: "captcha-token",
           },
           headers: {
             "ACCEPT" => "application/json",
           }

      expect(response.status).to eq(422)
      expect(response.parsed_body["errors"].first).to eq(
        I18n.t("sms.errors.captcha_not_configured"),
      )
      expect(a_request(:post, send_url)).not_to have_been_made
    end

    it "rejects an invalid phone number before calling the provider" do
      post "/sms/send_code.json",
           params: {
             sms_phone: "not-a-phone",
             captcha_token: "captcha-token",
           },
           headers: {
             "ACCEPT" => "application/json",
           }

      expect(response.status).to eq(422)
      expect(response.parsed_body["errors"].first).to eq(I18n.t("sms.errors.phone_invalid"))
      expect(a_request(:post, send_url)).not_to have_been_made
    end

    it "rejects a phone prefix that is not allowed" do
      SiteSetting.sms_allowed_phone_prefixes = "+86"

      post "/sms/send_code.json",
           params: {
             sms_phone: "+14155552671",
             captcha_token: "captcha-token",
           },
           headers: {
             "ACCEPT" => "application/json",
           }

      expect(response.status).to eq(422)
      expect(response.parsed_body["errors"].first).to eq(I18n.t("sms.errors.phone_invalid"))
      expect(a_request(:post, send_url)).not_to have_been_made
    end

    it "accepts a phone number from another configured prefix" do
      SiteSetting.sms_allowed_phone_prefixes = "+86|+852"

      post "/sms/send_code.json",
           params: {
             sms_phone: "+85291234567",
             captcha_token: "captcha-token",
           },
           headers: {
             "ACCEPT" => "application/json",
           }

      expect(response.status).to eq(200)
      expect(response.parsed_body["masked_phone"]).to eq("+8529******67")
    end

    it "records the request IP and user agent on the challenge" do
      post "/sms/send_code.json",
           params: {
             sms_phone: "13800138000",
             captcha_token: "captcha-token",
           },
           headers: {
             "ACCEPT" => "application/json",
             "HTTP_USER_AGENT" => "SMS Binding Test",
           }

      challenge = DiscourseSms::VerificationChallenge.find_by(user_id: user.id)
      expect(challenge.ip_address).to be_present
      expect(challenge.user_agent).to eq("SMS Binding Test")
    end

    it "does not reveal a phone bound to another account when sending" do
      DiscourseSms::PhoneBinding.create!(
        user: other_user,
        phone_number: phone,
        verified_at: Time.zone.now,
      )

      post "/sms/send_code.json",
           params: {
             sms_phone: "13800138000",
             captcha_token: "captcha-token",
           },
           headers: {
             "ACCEPT" => "application/json",
           }

      expect(response.status).to eq(200)
      expect(response.parsed_body["success"]).to eq(true)
      expect(a_request(:post, send_url)).to have_been_made.once
    end

    it "cleans up the challenge when the provider rejects the request" do
      stub_request(:post, send_url).to_return(status: 400, body: '{"message":"bad request"}')

      post "/sms/send_code.json",
           params: {
             sms_phone: "13800138000",
             captcha_token: "captcha-token",
           },
           headers: {
             "ACCEPT" => "application/json",
           }

      expect(response.status).to eq(422)
      expect(DiscourseSms::VerificationChallenge.count).to eq(0)
    end

    it "reports provider outages with a 503" do
      stub_request(:post, send_url).to_return(status: 503, body: "")

      post "/sms/send_code.json",
           params: {
             sms_phone: "13800138000",
             captcha_token: "captcha-token",
           },
           headers: {
             "ACCEPT" => "application/json",
           }

      expect(response.status).to eq(503)
      expect(response.parsed_body["errors"].first).to eq(I18n.t("sms.errors.provider_unavailable"))
    end
  end

  describe "changing an existing phone number" do
    let(:old_phone) { "+8613900139000" }

    before do
      DiscourseSms::PhoneBinding.create!(
        user: user,
        phone_number: old_phone,
        verified_at: 1.week.ago,
      )
      stub_request(:post, send_url).to_return(status: 200, body: '{"ok":true}')
      stub_request(:post, verify_url).to_return(status: 200, body: '{"success":true}')
    end

    it "still lets a member verify a bound number outside the allowed prefixes" do
      SiteSetting.sms_allowed_phone_prefixes = "+852"

      post "/sms/send_code.json",
           params: {
             purpose: "verify_current_phone",
             sms_phone: old_phone,
           },
           headers: {
             "ACCEPT" => "application/json",
           }

      expect(response.status).to eq(200)
      expect(a_request(:post, send_url)).to have_been_made
    end

    it "rejects a current phone number that does not match the binding" do
      post "/sms/send_code.json",
           params: {
             purpose: "verify_current_phone",
             sms_phone: "13800138000",
           },
           headers: {
             "ACCEPT" => "application/json",
           }

      expect(response.status).to eq(422)
      expect(response.parsed_body["errors"].first).to eq(
        I18n.t("sms.errors.current_phone_does_not_match"),
      )
      expect(a_request(:post, send_url)).not_to have_been_made
    end

    it "requires current phone verification before sending a new code" do
      post "/sms/send_code.json",
           params: {
             sms_phone: "13800138000",
           },
           headers: {
             "ACCEPT" => "application/json",
           }

      expect(response.status).to eq(422)
      expect(response.parsed_body["errors"].first).to eq(
        I18n.t("sms.errors.current_phone_verification_required"),
      )
      expect(a_request(:post, send_url)).not_to have_been_made
    end

    context "when phone changes are disabled" do
      before { SiteSetting.sms_allow_phone_change = false }

      it "rejects verifying the current phone" do
        post "/sms/send_code.json",
             params: {
               purpose: "verify_current_phone",
               sms_phone: "13900139000",
             },
             headers: {
               "ACCEPT" => "application/json",
             }

        expect(response.status).to eq(422)
        expect(response.parsed_body["errors"].first).to eq(
          I18n.t("sms.errors.phone_change_disabled"),
        )
        expect(a_request(:post, send_url)).not_to have_been_made
      end

      it "rejects sending a code to a new phone" do
        post "/sms/send_code.json",
             params: {
               sms_phone: "13800138000",
             },
             headers: {
               "ACCEPT" => "application/json",
             }

        expect(response.status).to eq(422)
        expect(response.parsed_body["errors"].first).to eq(
          I18n.t("sms.errors.phone_change_disabled"),
        )
        expect(a_request(:post, send_url)).not_to have_been_made
      end

      it "rejects a pre-issued new phone challenge" do
        DiscourseSms::VerificationChallenge.issue!(user: user, phone_number: phone, ttl: 10.minutes)

        post "/sms/verify_code.json",
             params: {
               sms_code: "123456",
             },
             headers: {
               "ACCEPT" => "application/json",
             }

        expect(response.status).to eq(422)
        expect(response.parsed_body["errors"].first).to eq(
          I18n.t("sms.errors.phone_change_disabled"),
        )
        expect(DiscourseSms::PhoneBinding.find_by(user_id: user.id).phone_number).to eq(old_phone)
        expect(a_request(:post, verify_url)).not_to have_been_made
      end
    end

    it "does not reveal a bound new phone until its code is verified" do
      post "/sms/send_code.json",
           params: {
             purpose: "verify_current_phone",
             sms_phone: "13900139000",
           },
           headers: {
             "ACCEPT" => "application/json",
           }

      post "/sms/verify_code.json",
           params: {
             sms_code: "123456",
             purpose: "verify_current_phone",
           },
           headers: {
             "ACCEPT" => "application/json",
           }

      DiscourseSms::PhoneBinding.create!(
        user: other_user,
        phone_number: phone,
        verified_at: Time.zone.now,
      )

      post "/sms/send_code.json",
           params: {
             sms_phone: "13800138000",
           },
           headers: {
             "ACCEPT" => "application/json",
           }

      expect(response.status).to eq(200)
      expect(a_request(:post, send_url)).to have_been_made.times(2)

      post "/sms/verify_code.json",
           params: {
             sms_code: "123456",
           },
           headers: {
             "ACCEPT" => "application/json",
           }

      expect(response.status).to eq(422)
      expect(response.parsed_body["errors"].first).to eq(I18n.t("sms.errors.phone_taken"))
      expect(DiscourseSms::PhoneBinding.find_by(user_id: user.id).phone_number).to eq(old_phone)
    end

    it "changes the phone only after verifying the current phone" do
      post "/sms/send_code.json",
           params: {
             purpose: "verify_current_phone",
             sms_phone: "13900139000",
           },
           headers: {
             "ACCEPT" => "application/json",
           }

      expect(response.status).to eq(200)
      expect(DiscourseSms::VerificationChallenge.find_by(user_id: user.id).phone_number).to eq(
        old_phone,
      )

      post "/sms/verify_code.json",
           params: {
             sms_code: "123456",
             purpose: "verify_current_phone",
           },
           headers: {
             "ACCEPT" => "application/json",
           }

      expect(response.status).to eq(200)
      expect(response.parsed_body["current_phone_verified"]).to eq(true)
      expect(DiscourseSms::PhoneBinding.find_by(user_id: user.id).phone_number).to eq(old_phone)

      post "/sms/send_code.json",
           params: {
             sms_phone: "13800138000",
           },
           headers: {
             "ACCEPT" => "application/json",
           }

      expect(response.status).to eq(200)

      post "/sms/verify_code.json",
           params: {
             sms_code: "123456",
           },
           headers: {
             "ACCEPT" => "application/json",
           }

      expect(response.status).to eq(200)
      expect(DiscourseSms::PhoneBinding.find_by(user_id: user.id).phone_number).to eq(phone)
      expect(DiscourseSms::PhoneHistory.order(:id).pluck(:event_type, :phone_number)).to eq(
        [["verify", old_phone], ["unbind", old_phone], ["bind", phone], ["verify", phone]],
      )
    end

    it "emits a user_updated webhook with the change source" do
      Fabricate(:user_web_hook)

      post "/sms/send_code.json",
           params: {
             purpose: "verify_current_phone",
             sms_phone: "13900139000",
           },
           headers: {
             "ACCEPT" => "application/json",
           }
      expect(response.status).to eq(200)

      post "/sms/verify_code.json",
           params: {
             sms_code: "123456",
             purpose: "verify_current_phone",
           },
           headers: {
             "ACCEPT" => "application/json",
           }
      expect(response.status).to eq(200)

      post "/sms/send_code.json",
           params: {
             sms_phone: "13800138000",
           },
           headers: {
             "ACCEPT" => "application/json",
           }
      expect(response.status).to eq(200)

      post "/sms/verify_code.json",
           params: {
             sms_code: "123456",
           },
           headers: {
             "ACCEPT" => "application/json",
           }
      expect(response.status).to eq(200)

      job_args =
        Jobs::EmitWebHookEvent
          .jobs
          .map { |job| job["args"].first }
          .find { |args| args["event_name"] == "user_updated" }
      payload = JSON.parse(job_args["payload"])
      expect(payload["sms_phone_source"]).to eq("change")
      expect(payload["sms_phone_previous_masked"]).to eq(DiscourseSms::PhoneNumber.mask(old_phone))
      expect(payload["sms_phone_masked"]).to eq(DiscourseSms::PhoneNumber.mask(phone))
    end
  end

  describe "#verify_code" do
    before do
      DiscourseSms::VerificationChallenge.issue!(user: user, phone_number: phone, ttl: 10.minutes)
      stub_request(:post, verify_url).to_return(status: 200, body: '{"success":true}')
    end

    it "binds the verified phone number" do
      events =
        DiscourseEvent.track_events(:user_updated) do
          post "/sms/verify_code.json",
               params: {
                 sms_code: "123456",
               },
               headers: {
                 "ACCEPT" => "application/json",
               }
        end

      expect(response.status).to eq(200)
      expect(response.parsed_body["bound"]).to eq(true)
      expect(response.parsed_body["masked_phone"]).to eq("+8613******00")

      binding = DiscourseSms::PhoneBinding.find_by(user_id: user.id)
      expect(binding.phone_number).to eq(phone)
      expect(DiscourseSms::VerificationChallenge.count).to eq(0)
      expect(DiscourseSms::PhoneHistory.order(:id).pluck(:event_type, :phone_number)).to eq(
        [["bind", phone], ["verify", phone]],
      )
      expect(events.size).to eq(1)
      expect(events.first[:params]).to eq([user, %w[sms_phone]])
    end

    it "enqueues a user_updated webhook with the bind source" do
      Fabricate(:user_web_hook)

      post "/sms/verify_code.json",
           params: {
             sms_code: "123456",
           },
           headers: {
             "ACCEPT" => "application/json",
           }

      expect(response.status).to eq(200)
      job_args =
        Jobs::EmitWebHookEvent
          .jobs
          .map { |job| job["args"].first }
          .find { |args| args["event_name"] == "user_updated" }
      payload = JSON.parse(job_args["payload"])
      expect(payload["sms_phone_source"]).to eq("bind")
      expect(payload["sms_phone_masked"]).to eq("+8613******00")
    end

    it "binds a debug phone number using the code stored in Redis" do
      SiteSetting.sms_debug_phone_numbers = "13800138000"
      stub_request(:post, send_url).to_return(status: 200, body: '{"ok":true}')

      post "/sms/send_code.json",
           params: {
             sms_phone: "13800138000",
             captcha_token: "captcha-token",
           },
           headers: {
             "ACCEPT" => "application/json",
           }

      expect(a_request(:post, send_url)).not_to have_been_made
      code = Discourse.redis.get(DiscourseSms::DebugVerification.redis_key(phone))
      expect(code).to match(/\A\d{6}\z/)

      post "/sms/verify_code.json",
           params: {
             sms_code: code,
           },
           headers: {
             "ACCEPT" => "application/json",
           }

      expect(response.status).to eq(200)
      expect(response.parsed_body["bound"]).to eq(true)
      expect(a_request(:post, verify_url)).not_to have_been_made
      expect(Discourse.redis.get(DiscourseSms::DebugVerification.redis_key(phone))).to be_nil
      expect(DiscourseSms::PhoneBinding.find_by(user_id: user.id).phone_number).to eq(phone)
    end

    it "binds a debug username using the code stored in Redis" do
      SiteSetting.sms_debug_usernames = user.username
      stub_request(:post, send_url).to_return(status: 200, body: '{"ok":true}')

      post "/sms/send_code.json",
           params: {
             sms_phone: "13800138000",
             captcha_token: "captcha-token",
           },
           headers: {
             "ACCEPT" => "application/json",
           }

      expect(a_request(:post, send_url)).not_to have_been_made
      code = Discourse.redis.get(DiscourseSms::DebugVerification.redis_key(phone))
      expect(code).to match(/\A\d{6}\z/)

      post "/sms/verify_code.json",
           params: {
             sms_code: code,
           },
           headers: {
             "ACCEPT" => "application/json",
           }

      expect(response.status).to eq(200)
      expect(response.parsed_body["bound"]).to eq(true)
      expect(a_request(:post, verify_url)).not_to have_been_made
      expect(DiscourseSms::PhoneBinding.find_by(user_id: user.id).phone_number).to eq(phone)
    end

    it "counts an incorrect debug code as an attempt without calling the provider" do
      SiteSetting.sms_debug_phone_numbers = phone
      code = DiscourseSms::DebugVerification.issue_code(phone: phone, user: user, ttl: 10.minutes)
      wrong = code == "000000" ? "111111" : "000000"

      post "/sms/verify_code.json",
           params: {
             sms_code: wrong,
           },
           headers: {
             "ACCEPT" => "application/json",
           }

      expect(response.status).to eq(422)
      expect(response.parsed_body["errors"].first).to eq(I18n.t("sms.errors.code_invalid"))
      expect(DiscourseSms::VerificationChallenge.find_by(user_id: user.id).attempts).to eq(1)
      expect(a_request(:post, verify_url)).not_to have_been_made
    end

    it "still binds an unbound account when phone changes are disabled" do
      SiteSetting.sms_allow_phone_change = false

      post "/sms/verify_code.json",
           params: {
             sms_code: "123456",
           },
           headers: {
             "ACCEPT" => "application/json",
           }

      expect(response.status).to eq(200)
      expect(response.parsed_body["bound"]).to eq(true)
    end

    it "increments attempts when the code is invalid" do
      SiteSetting.sms_verify_success_json_path = "valid"
      SiteSetting.sms_verify_success_value = "true"
      stub_request(:post, verify_url).to_return(status: 200, body: '{"valid":false}')

      post "/sms/verify_code.json",
           params: {
             sms_code: "000000",
           },
           headers: {
             "ACCEPT" => "application/json",
           }

      expect(response.status).to eq(422)
      expect(response.parsed_body["errors"].first).to eq(I18n.t("sms.errors.code_invalid"))
      expect(DiscourseSms::VerificationChallenge.find_by(user_id: user.id).attempts).to eq(1)
      expect(DiscourseSms::PhoneBinding.count).to eq(0)
    end

    it "rejects a malformed code without calling the provider" do
      post "/sms/verify_code.json",
           params: {
             sms_code: "abc",
           },
           headers: {
             "ACCEPT" => "application/json",
           }

      expect(response.status).to eq(422)
      expect(response.parsed_body["errors"].first).to eq(I18n.t("sms.errors.code_invalid_format"))
      expect(a_request(:post, verify_url)).not_to have_been_made
    end

    it "rejects an expired code" do
      DiscourseSms::VerificationChallenge.find_by(user_id: user.id).update!(
        expires_at: 1.minute.ago,
      )

      post "/sms/verify_code.json",
           params: {
             sms_code: "123456",
           },
           headers: {
             "ACCEPT" => "application/json",
           }

      expect(response.status).to eq(422)
      expect(response.parsed_body["errors"].first).to eq(I18n.t("sms.errors.code_expired"))
    end

    it "rejects verification without a prior code request" do
      DiscourseSms::VerificationChallenge.delete_all

      post "/sms/verify_code.json",
           params: {
             sms_code: "123456",
           },
           headers: {
             "ACCEPT" => "application/json",
           }

      expect(response.status).to eq(422)
      expect(response.parsed_body["errors"].first).to eq(I18n.t("sms.errors.code_not_requested"))
    end

    it "locks the challenge after too many attempts" do
      DiscourseSms::VerificationChallenge.find_by(user_id: user.id).update!(attempts: 5)

      post "/sms/verify_code.json",
           params: {
             sms_code: "123456",
           },
           headers: {
             "ACCEPT" => "application/json",
           }

      expect(response.status).to eq(422)
      expect(response.parsed_body["errors"].first).to eq(I18n.t("sms.errors.too_many_attempts"))
      expect(a_request(:post, verify_url)).not_to have_been_made
    end

    it "rejects a phone number taken by another account" do
      DiscourseSms::PhoneBinding.create!(
        user: other_user,
        phone_number: phone,
        verified_at: Time.zone.now,
      )

      post "/sms/verify_code.json",
           params: {
             sms_code: "123456",
           },
           headers: {
             "ACCEPT" => "application/json",
           }

      expect(response.status).to eq(422)
      expect(response.parsed_body["errors"].first).to eq(I18n.t("sms.errors.phone_taken"))
      expect(DiscourseSms::PhoneBinding.find_by(user_id: user.id)).to be_nil
    end

    it "reports provider outages with a 503" do
      stub_request(:post, verify_url).to_return(status: 503, body: "")

      post "/sms/verify_code.json",
           params: {
             sms_code: "123456",
           },
           headers: {
             "ACCEPT" => "application/json",
           }

      expect(response.status).to eq(503)
      expect(response.parsed_body["errors"].first).to eq(I18n.t("sms.errors.provider_unavailable"))
    end
  end

  describe "#captcha_page" do
    it "serves the forum-hosted captcha page without a login" do
      get "/sms/captcha"

      expect(response.status).to eq(200)
      expect(response.body).to include("initCaptcha")
      expect(response.headers["Content-Security-Policy"]).to include("'unsafe-inline'")
    end
  end

  describe "#config" do
    it "returns public settings without secrets" do
      get "/sms/config.json"

      expect(response.status).to eq(200)
      json = response.parsed_body
      expect(json["enabled"]).to eq(true)
      expect(json["default_country_code"]).to eq("86")
      expect(json["allowed_phone_prefixes"]).to eq(["+86"])
      expect(json["registration_enabled"]).to eq(false)
      expect(json).not_to have_key("sms_auth_token")
      expect(json).not_to have_key("captcha_secret")
    end

    it "reports app registration independently of the web signup switch" do
      SiteSetting.sms_require_phone_on_signup = false
      SiteSetting.sms_require_phone_on_app_signup = true

      get "/sms/config.json"

      expect(response.status).to eq(200)
      expect(response.parsed_body["registration_enabled"]).to eq(true)
      expect(response.parsed_body["require_phone_on_signup"]).to eq(false)
      expect(response.parsed_body["require_phone_on_app_signup"]).to eq(true)
    end
  end

  describe "App registration endpoints" do
    before { SiteSetting.sms_require_phone_on_app_signup = true }

    it "does not require CSRF and returns a machine-readable phone_invalid" do
      post "/sms/app/registration/send_code.json", params: { sms_phone: "123" }

      expect(response.status).to eq(422)
      expect(response.parsed_body["error"]).to eq("sms.phone_invalid")
    end

    it "works when the web signup switch is off" do
      SiteSetting.sms_require_phone_on_signup = false

      post "/sms/app/registration/send_code.json", params: { sms_phone: "123" }

      expect(response.status).to eq(422)
      expect(response.parsed_body["error"]).to eq("sms.phone_invalid")
    end

    it "returns sms.app_registration_disabled when the app switch is off" do
      SiteSetting.sms_require_phone_on_app_signup = false

      post "/sms/app/registration/send_code.json", params: { sms_phone: phone }

      expect(response.status).to eq(422)
      expect(response.parsed_body["error"]).to eq("sms.app_registration_disabled")
    end
  end
end
