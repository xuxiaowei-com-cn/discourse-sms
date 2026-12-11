# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Phone binding guard" do
  fab!(:user)
  fab!(:other_user, :user)
  fab!(:topic)
  fab!(:channel, :chat_channel)

  before do
    SiteSetting.chat_enabled = true
    SiteSetting.chat_allowed_groups = Group::AUTO_GROUPS[:everyone]
    SiteSetting.sms_enabled = true
    SiteSetting.sms_require_phone_binding = true
    SiteSetting.sms_skip_phone_binding_groups = ""
    SiteSetting.sms_skip_phone_binding_usernames = ""
    channel.add(user)
    sign_in(user)
  end

  def bind(user)
    DiscourseSms::PhoneBinding.create!(
      user: user,
      phone_number: "+8613800138000",
      verified_at: Time.zone.now,
    )
  end

  def expect_phone_binding_error(status = 403)
    expect(response.status).to eq(status)
    expect(response.parsed_body["error_type"]).to eq("sms_phone_binding_required")
    expect(response.parsed_body["errors"]).to contain_exactly(
      I18n.t("sms.errors.phone_binding_required"),
    )
  end

  it "returns the specific error for a new topic" do
    post "/posts.json",
         params: {
           title: "test topic",
           raw: "test body",
           category: topic.category_id,
         }
    expect_phone_binding_error
  end

  it "returns the specific error for a reply" do
    post "/posts.json", params: { topic_id: topic.id, raw: "test reply body" }
    expect_phone_binding_error
  end

  it "returns the specific error for a private message" do
    post "/posts.json",
         params: {
           title: "test private message",
           raw: "test private message body",
           archetype: "private_message",
           target_recipients: other_user.username,
         }
    expect_phone_binding_error
  end

  it "returns the specific error for a chat message" do
    post "/chat/#{channel.id}.json", params: { message: "test chat message" }
    expect_phone_binding_error
  end

  it "allows verified members to send chat messages" do
    bind(user)

    expect { post "/chat/#{channel.id}.json", params: { message: "test chat message" } }.to change {
      channel.chat_messages.count
    }.by(1)
    expect(response.status).to eq(200)
  end
end
