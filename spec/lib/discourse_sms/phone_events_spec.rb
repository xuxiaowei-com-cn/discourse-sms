# frozen_string_literal: true

require "rails_helper"

RSpec.describe DiscourseSms::PhoneEvents do
  fab!(:user)
  fab!(:user_web_hook)

  let(:phone) { "+8613800138000" }
  let(:previous_phone) { "+85291234567" }

  before do
    SiteSetting.sms_enabled = true
    SiteSetting.sms_webhook_include_phone_number = false
  end

  def bind_phone
    DiscourseSms::PhoneBinding.create!(user: user, phone_number: phone, verified_at: Time.zone.now)
  end

  def user_updated_payload
    job_args =
      Jobs::EmitWebHookEvent
        .jobs
        .flat_map { |job| job["args"] }
        .find { |args| args["event_name"] == "user_updated" }
    return if job_args.nil?

    JSON.parse(job_args["payload"])
  end

  describe ".source_for" do
    it "classifies the phone verification source" do
      expect(described_class.source_for(nil, phone)).to eq("bind")
      expect(described_class.source_for(previous_phone, phone)).to eq("change")
      expect(described_class.source_for(phone, phone)).to eq("reverify")
    end
  end

  it "emits a user_updated event with the sms_phone change" do
    events =
      DiscourseEvent.track_events(:user_updated) { described_class.verified(user, source: "bind") }

    expect(events.size).to eq(1)
    expect(events.first[:params]).to eq([user, %w[sms_phone]])
    expect(described_class.current).to be_nil
  end

  it "includes the masked phone, verification time and source in the payload" do
    bind_phone

    described_class.verified(user, source: "bind")

    payload = user_updated_payload
    expect(payload["sms_phone_masked"]).to eq("+8613******00")
    expect(payload["sms_phone_verified_at"]).to be_present
    expect(payload["sms_phone_source"]).to eq("bind")
    expect(payload).not_to have_key("sms_phone_number")
    expect(payload).not_to have_key("sms_phone_previous_masked")
  end

  it "includes the full phone number only when the setting is enabled" do
    SiteSetting.sms_webhook_include_phone_number = true
    bind_phone

    described_class.verified(user, source: "bind")

    expect(user_updated_payload["sms_phone_number"]).to eq(phone)
  end

  it "includes the previous masked phone for a change" do
    bind_phone

    described_class.verified(user, source: "change", previous_phone: previous_phone)

    payload = user_updated_payload
    expect(payload["sms_phone_source"]).to eq("change")
    expect(payload["sms_phone_previous_masked"]).to eq("+8529******67")
  end

  it "logs listener failures instead of breaking phone verification" do
    allow(DiscourseEvent).to receive(:trigger).and_raise(StandardError, "boom")

    expect { described_class.verified(user, source: "bind") }.not_to raise_error
    expect(described_class.current).to be_nil
  end
end
