import Component from "@glimmer/component";
import { tracked } from "@glimmer/tracking";
import { on } from "@ember/modifier";
import { action } from "@ember/object";
import { service } from "@ember/service";
import { modifier } from "ember-modifier";
import { ajax } from "discourse/lib/ajax";
import { extractError } from "discourse/lib/ajax-error";
import loadScript from "discourse/lib/load-script";
import DNativeSelect from "discourse/ui-kit/d-native-select";
import { i18n } from "discourse-i18n";
import { defaultPhonePrefix, phonePrefixOptions } from "../lib/phone-prefixes";

const CAPTCHA_CALLBACK = "discourseSmsCaptchaLoaded";
const CAPTCHA_LOAD_TIMEOUT = 15000;
const HCAPTCHA_PROVIDER = "hcaptcha";
const RECAPTCHA_V2_PROVIDER = "recaptcha_v2";
const RECAPTCHA_V3_PROVIDER = "recaptcha_v3";

export default class SmsPhoneForm extends Component {
  @service siteSettings;
  @service currentUser;
  @service router;

  @tracked loading = true;
  @tracked binding = { bound: false };
  @tracked editing = false;
  @tracked verifyingCurrent = false;
  @tracked phone = "";
  @tracked phonePrefix = null;
  @tracked code = "";
  @tracked codeSent = false;
  @tracked sending = false;
  @tracked verifying = false;
  @tracked error = null;
  @tracked codeError = null;
  @tracked success = null;
  @tracked resendRemaining = 0;
  @tracked captchaToken = null;
  @tracked captchaSolved = false;
  @tracked captchaLoadFailed = false;

  renderCaptcha = modifier((element) => {
    if (!this.showCaptchaWidget || !this.captchaConfigured) {
      return;
    }

    let cancelled = false;
    this.#renderCaptchaWidget(element).catch(() => {
      if (!cancelled) {
        this.captchaLoadFailed = true;
      }
    });

    return () => {
      cancelled = true;
      this.#teardownCaptchaWidget();
    };
  });
  reloadForProfile = modifier(() => {
    this.loadStatus();
  });
  #captchaWidgetId = null;
  #captchaScriptPromise = null;
  #cooldownTimer = null;

  willDestroy() {
    clearInterval(this.#cooldownTimer);
    this.#teardownCaptchaWidget();
    super.willDestroy(...arguments);
  }

  get enabled() {
    return Boolean(this.siteSettings.sms_enabled);
  }

  get profileUsername() {
    const path = this.router.currentURL || window.location.pathname;
    const match = path?.match(
      /(?:^|\/)u\/([^/]+)\/preferences\/security(?:\?|$)/
    );
    return match ? decodeURIComponent(match[1]).toLowerCase() : null;
  }

  get currentUsername() {
    return (
      this.currentUser?.username_lower || this.currentUser?.username
    )?.toLowerCase();
  }

  get viewingOtherUser() {
    return Boolean(
      this.profileUsername &&
      this.currentUsername &&
      this.profileUsername !== this.currentUsername
    );
  }

  get canManage() {
    return Boolean(
      this.currentUser?.id &&
      !this.viewingOtherUser &&
      (!this.args.model || this.args.model.id === this.currentUser.id)
    );
  }

  get canViewOtherUser() {
    return Boolean(this.currentUser?.admin && this.viewingOtherUser);
  }

  get canViewSection() {
    return this.canManage || this.canViewOtherUser;
  }

  get phoneChangeAllowed() {
    return Boolean(this.siteSettings.sms_allow_phone_change);
  }

  get captchaProvider() {
    if (!this.siteSettings.discourse_captcha_enabled) {
      return null;
    }

    const provider = this.siteSettings.discourse_captcha_provider;
    return [
      HCAPTCHA_PROVIDER,
      RECAPTCHA_V2_PROVIDER,
      RECAPTCHA_V3_PROVIDER,
    ].includes(provider)
      ? provider
      : null;
  }

  get captchaSiteKey() {
    switch (this.captchaProvider) {
      case HCAPTCHA_PROVIDER:
        return this.siteSettings.hcaptcha_site_key;
      case RECAPTCHA_V2_PROVIDER:
        return this.siteSettings.recaptcha_v2_site_key;
      case RECAPTCHA_V3_PROVIDER:
        return this.siteSettings.recaptcha_v3_site_key;
      default:
        return null;
    }
  }

  get captchaRequired() {
    return Boolean(this.siteSettings.sms_require_captcha);
  }

  get captchaConfigured() {
    return (
      !this.captchaRequired ||
      Boolean(this.captchaProvider && this.captchaSiteKey)
    );
  }

  get showCaptchaWidget() {
    return (
      this.captchaRequired &&
      (this.captchaProvider === HCAPTCHA_PROVIDER ||
        this.captchaProvider === RECAPTCHA_V2_PROVIDER)
    );
  }

  get captchaApiName() {
    return this.captchaProvider === HCAPTCHA_PROVIDER
      ? "hcaptcha"
      : "grecaptcha";
  }

  get phonePrefixes() {
    return phonePrefixOptions(this.siteSettings);
  }

  get selectedPhonePrefix() {
    if (this.phonePrefix && this.phonePrefixes.includes(this.phonePrefix)) {
      return this.phonePrefix;
    }
    return defaultPhonePrefix(this.siteSettings);
  }

  get phoneDigits() {
    return this.phone.replace(/\D/g, "");
  }

  get phoneMissing() {
    return this.verifyingCurrent ? !this.phone.trim() : !this.phoneDigits;
  }

  // Verifying the currently bound number accepts a full international number,
  // so that a binding outside the allowed prefix list can still be verified.
  get submittedPhone() {
    const value = this.phone.trim();
    if (
      this.verifyingCurrent ||
      value.startsWith("+") ||
      value.startsWith("00")
    ) {
      return value;
    }
    return `${this.selectedPhonePrefix}${this.phoneDigits}`;
  }

  get phonePlaceholder() {
    return i18n(
      this.verifyingCurrent
        ? "sms.current_phone_placeholder"
        : "sms.phone_placeholder"
    );
  }

  get sendDisabled() {
    return (
      this.sending ||
      this.resendRemaining > 0 ||
      this.phoneMissing ||
      !this.captchaConfigured
    );
  }

  get verifyDisabled() {
    return this.verifying || !this.code.trim();
  }

  @action
  async loadStatus() {
    if (!this.enabled || !this.canViewSection) {
      this.loading = false;
      return;
    }

    this.loading = true;
    this.error = null;

    const url = this.viewingOtherUser
      ? `/sms/users/${encodeURIComponent(this.profileUsername)}/status.json`
      : "/sms/status.json";

    try {
      this.binding = await ajax(url);
    } catch (error) {
      this.error = extractError(error, i18n("sms.errors.generic"));
    } finally {
      this.loading = false;
    }
  }

  @action
  startEditing() {
    if (this.binding.bound && !this.phoneChangeAllowed) {
      return;
    }

    this.editing = true;
    this.verifyingCurrent = Boolean(this.binding.bound);
    this.phone = "";
    this.code = "";
    this.codeSent = false;
    this.error = null;
    this.codeError = null;
    this.success = null;
    this.captchaToken = null;
    this.captchaLoadFailed = false;

    if (
      this.captchaRequired &&
      this.captchaProvider === RECAPTCHA_V3_PROVIDER
    ) {
      this.#ensureCaptchaApi().catch(() => {
        this.captchaLoadFailed = true;
      });
    }
  }

  @action
  cancelEditing() {
    this.editing = false;
    this.verifyingCurrent = false;
    this.phone = "";
    this.code = "";
    this.codeSent = false;
    this.error = null;
    this.codeError = null;
    this.success = null;
    this.#resetCaptchaWidget();
  }

  @action
  onPhoneInput(event) {
    this.phone = event.target.value;
    this.error = null;
    this.codeError = null;
  }

  @action
  onPrefixChange(prefix) {
    this.phonePrefix = prefix;
    this.error = null;
    this.codeError = null;
  }

  @action
  onCodeInput(event) {
    this.code = event.target.value;
    this.codeError = null;
  }

  @action
  async sendCode(event) {
    event?.preventDefault?.();

    if (this.sending || this.verifying || this.resendRemaining > 0) {
      return;
    }

    if (this.captchaRequired && !this.captchaConfigured) {
      this.error = i18n("sms.captcha.unavailable");
      return;
    }

    if (this.phoneMissing) {
      this.error = i18n("sms.errors.phone_invalid");
      return;
    }

    this.sending = true;
    this.error = null;
    this.codeError = null;
    this.success = null;

    try {
      let token = null;

      if (this.captchaRequired) {
        token = await this.#obtainCaptchaToken();
        if (!token) {
          this.error = this.captchaLoadFailed
            ? i18n("sms.captcha.load_failed")
            : i18n("sms.captcha.required");
          return;
        }

        this.captchaLoadFailed = false;
      }

      const data = this.verifyingCurrent
        ? {
            purpose: "verify_current_phone",
            sms_phone: this.submittedPhone,
          }
        : { sms_phone: this.submittedPhone };

      if (token) {
        data.captcha_token = token;
      }

      const result = await ajax("/sms/send_code.json", {
        type: "POST",
        data,
      });

      this.codeSent = true;
      this.codeError = null;
      this.success = this.verifyingCurrent
        ? i18n("sms.change_phone.current_code_sent")
        : i18n("sms.success.code_sent");
      this.#startCooldown(result.resend_after);
      // The captcha token was consumed by this request. Keep the widget
      // greyed out while the resend cooldown runs and reset it once the user
      // is allowed to request another code.
      this.captchaToken = null;
    } catch (error) {
      this.error = this.#errorMessage(error);
      this.#resetCaptchaWidget();
    } finally {
      this.sending = false;
    }
  }

  @action
  async verifyCode(event) {
    event?.preventDefault?.();

    if (this.verifying || this.sending) {
      return;
    }

    if (!this.code.trim()) {
      this.codeError = i18n("sms.errors.code_required");
      return;
    }

    this.verifying = true;
    this.error = null;
    this.codeError = null;
    this.success = null;

    try {
      const data = { sms_code: this.code.trim() };
      if (this.verifyingCurrent) {
        data.purpose = "verify_current_phone";
      }

      const result = await ajax("/sms/verify_code.json", {
        type: "POST",
        data,
      });

      if (this.verifyingCurrent) {
        this.verifyingCurrent = false;
        this.codeSent = false;
        this.code = "";
        this.phone = "";
        this.codeError = null;
        this.success = i18n("sms.change_phone.current_verified");
        this.#resetCaptchaWidget();
        return;
      }

      this.binding = result;
      this.editing = false;
      this.codeSent = false;
      this.code = "";
      this.phone = "";
      this.codeError = null;
      this.success = i18n("sms.success.verified");
      this.#syncCurrentUser(result);
      this.#resetCaptchaWidget();
    } catch (error) {
      this.codeError = extractError(error, i18n("sms.errors.generic"));
    } finally {
      this.verifying = false;
    }
  }

  #syncCurrentUser(binding) {
    if (!this.canManage) {
      return;
    }

    this.currentUser.set("sms_phone_verified", Boolean(binding.bound));
    this.currentUser.set("sms_phone_masked", binding.masked_phone);
    this.currentUser.set("sms_phone_binding_required", false);
  }

  #errorMessage(error) {
    if (this.captchaLoadFailed) {
      return i18n("sms.captcha.load_failed");
    }

    return extractError(error, i18n("sms.errors.generic"));
  }

  async #obtainCaptchaToken() {
    if (this.captchaProvider === RECAPTCHA_V3_PROVIDER) {
      try {
        const api = await this.#ensureCaptchaApi();
        await new Promise((resolve) => api.ready(resolve));
        return await api.execute(this.captchaSiteKey, { action: "signup" });
      } catch {
        this.captchaLoadFailed = true;
        return null;
      }
    }

    return this.captchaToken;
  }

  async #ensureCaptchaApi() {
    const api = window[this.captchaApiName];
    if (api) {
      return api;
    }

    if (!this.#captchaScriptPromise) {
      this.#captchaScriptPromise = this.#loadCaptchaScript().catch((error) => {
        this.#captchaScriptPromise = null;
        throw error;
      });
    }

    return this.#captchaScriptPromise;
  }

  #loadCaptchaScript() {
    const apiName = this.captchaApiName;

    return new Promise((resolve, reject) => {
      const previousCallback = window[CAPTCHA_CALLBACK];
      let settled = false;
      let poll;
      let timeout;

      const cleanup = () => {
        clearInterval(poll);
        clearTimeout(timeout);

        if (previousCallback) {
          window[CAPTCHA_CALLBACK] = previousCallback;
        } else {
          delete window[CAPTCHA_CALLBACK];
        }
      };

      const succeed = () => {
        if (settled || !window[apiName]) {
          return;
        }

        settled = true;
        cleanup();
        resolve(window[apiName]);
      };

      const fail = (error) => {
        if (settled) {
          return;
        }

        settled = true;
        cleanup();
        reject(error);
      };

      window[CAPTCHA_CALLBACK] = succeed;
      poll = setInterval(() => {
        if (window[apiName]) {
          succeed();
        }
      }, 100);
      timeout = setTimeout(
        () => fail(new Error("Captcha load timed out")),
        CAPTCHA_LOAD_TIMEOUT
      );

      loadScript(this.#captchaScriptUrl()).catch(fail);
    });
  }

  #captchaScriptUrl() {
    const callback = encodeURIComponent(CAPTCHA_CALLBACK);

    switch (this.captchaProvider) {
      case HCAPTCHA_PROVIDER:
        return `https://js.hcaptcha.com/1/api.js?onload=${callback}&render=explicit`;
      case RECAPTCHA_V2_PROVIDER:
        return `https://www.google.com/recaptcha/api.js?onload=${callback}&render=explicit`;
      case RECAPTCHA_V3_PROVIDER:
        return `https://www.google.com/recaptcha/api.js?onload=${callback}&render=${encodeURIComponent(
          this.captchaSiteKey
        )}`;
      default:
        return null;
    }
  }

  async #renderCaptchaWidget(element) {
    const api = await this.#ensureCaptchaApi();
    if (!element?.isConnected) {
      return;
    }

    this.captchaToken = null;
    this.captchaSolved = false;
    this.#captchaWidgetId = api.render(element, {
      sitekey: this.captchaSiteKey,
      callback: (token) => {
        this.captchaToken = token;
        this.captchaSolved = true;
        this.error = null;
      },
      "expired-callback": () => {
        this.captchaToken = null;
        this.captchaSolved = false;
      },
      "error-callback": () => {
        this.captchaToken = null;
        this.captchaSolved = false;
        this.captchaLoadFailed = true;
      },
    });
  }

  #resetCaptchaWidget() {
    const api = window[this.captchaApiName];
    if (api?.reset && this.#captchaWidgetId !== null) {
      try {
        api.reset(this.#captchaWidgetId);
      } catch {
        // The widget may already have been removed with the form.
      }
    }

    this.captchaToken = null;
    this.captchaSolved = false;
  }

  #teardownCaptchaWidget() {
    this.#resetCaptchaWidget();
    this.#captchaWidgetId = null;
  }

  #startCooldown(seconds) {
    const duration = Number.parseInt(seconds, 10) || 0;

    clearInterval(this.#cooldownTimer);
    this.resendRemaining = Math.max(duration, 0);

    if (this.resendRemaining === 0) {
      this.#resetCaptchaWidget();
      return;
    }

    this.#cooldownTimer = setInterval(() => {
      this.resendRemaining = Math.max(this.resendRemaining - 1, 0);

      if (this.resendRemaining === 0) {
        clearInterval(this.#cooldownTimer);
        this.#resetCaptchaWidget();
      }
    }, 1000);
  }

  <template>
    {{#if this.enabled}}
      {{#if this.canViewSection}}
        <div
          class="control-group pref-sms-phone"
          data-setting-name="user-sms-phone"
          {{this.reloadForProfile this.profileUsername}}
        >
          <label class="control-label">{{i18n "sms.title"}}</label>
          <div class="instructions">
            {{#if this.viewingOtherUser}}
              {{i18n
                "sms.admin_view.description"
                username=this.profileUsername
              }}
            {{else if this.verifyingCurrent}}
              {{i18n "sms.change_phone.verify_current_hint"}}
            {{else}}
              {{i18n "sms.description"}}
            {{/if}}
          </div>

          <div class="controls">
            {{#if this.loading}}
              <div class="sms-phone-loading">{{i18n "loading"}}</div>
            {{else}}
              {{#if this.binding.bound}}
                <div class="sms-phone-status">
                  <span class="sms-phone-number">
                    {{this.binding.masked_phone}}
                  </span>
                  <span class="sms-phone-badge">{{i18n
                      "sms.status.verified"
                    }}</span>
                </div>
              {{else}}
                <div class="sms-phone-status sms-phone-status--empty">
                  {{#if this.viewingOtherUser}}
                    {{i18n
                      "sms.admin_view.not_bound"
                      username=this.profileUsername
                    }}
                  {{else}}
                    {{i18n "sms.not_bound"}}
                  {{/if}}
                </div>
              {{/if}}

              {{#if this.canManage}}
                {{#unless this.editing}}
                  {{#if this.binding.bound}}
                    {{#if this.phoneChangeAllowed}}
                      <button
                        type="button"
                        class="btn btn-default"
                        {{on "click" this.startEditing}}
                      >
                        {{i18n "sms.change"}}
                      </button>
                    {{else}}
                      <div class="instructions">{{i18n
                          "sms.change_disabled"
                        }}</div>
                    {{/if}}
                  {{else}}
                    <button
                      type="button"
                      class="btn btn-default"
                      {{on "click" this.startEditing}}
                    >
                      {{i18n "sms.bind"}}
                    </button>
                  {{/if}}
                {{/unless}}
              {{/if}}

              {{#if this.error}}
                <div class="alert alert-error">{{this.error}}</div>
              {{/if}}
              {{#if this.success}}
                <div class="alert alert-success">{{this.success}}</div>
              {{/if}}

              {{#if this.editing}}
                <div class="sms-phone-form">
                  <label class="control-label" for="sms-phone-number">
                    {{#if this.verifyingCurrent}}
                      {{i18n "sms.current_phone_label"}}
                    {{else}}
                      {{i18n "sms.phone_label"}}
                    {{/if}}
                  </label>
                  <div class="sms-phone-field">
                    {{#unless this.verifyingCurrent}}
                      <DNativeSelect
                        class="sms-phone-prefix"
                        @value={{this.selectedPhonePrefix}}
                        @onChange={{this.onPrefixChange}}
                        @includeNone={{false}}
                        disabled={{this.codeSent}}
                        aria-label={{i18n "sms.phone_prefix_label"}}
                        as |select|
                      >
                        {{#each this.phonePrefixes as |prefix|}}
                          <select.Option
                            @value={{prefix}}
                          >{{prefix}}</select.Option>
                        {{/each}}
                      </DNativeSelect>
                    {{/unless}}
                    <input
                      id="sms-phone-number"
                      class="input-large sms-phone-input"
                      type="text"
                      inputmode="tel"
                      autocomplete="off"
                      autocapitalize="none"
                      spellcheck="false"
                      data-1p-ignore
                      data-lpignore="true"
                      data-form-type="other"
                      disabled={{this.codeSent}}
                      placeholder={{this.phonePlaceholder}}
                      value={{this.phone}}
                      {{on "input" this.onPhoneInput}}
                    />
                  </div>
                  <div class="instructions">
                    {{#if this.verifyingCurrent}}
                      {{i18n "sms.change_phone.enter_current_hint"}}
                    {{else}}
                      {{i18n "sms.phone_hint"}}
                    {{/if}}
                  </div>

                  {{#unless this.captchaRequired}}
                    <div class="instructions">{{i18n
                        "sms.captcha.not_required"
                      }}</div>
                  {{/unless}}

                  {{#if this.captchaRequired}}
                    {{#if this.captchaConfigured}}
                      {{#if this.showCaptchaWidget}}
                        <div
                          class="sms-captcha
                            {{if this.captchaSolved 'sms-captcha--solved'}}"
                        >
                          <div
                            class="sms-captcha-widget"
                            {{this.renderCaptcha}}
                          ></div>
                          <div class="instructions">
                            {{#if this.captchaSolved}}
                              {{i18n "sms.captcha.solved"}}
                            {{else}}
                              {{i18n "sms.captcha.hint"}}
                            {{/if}}
                          </div>
                        </div>
                      {{/if}}
                      {{#if this.captchaLoadFailed}}
                        <div class="alert alert-error">
                          {{i18n "sms.captcha.load_failed"}}
                        </div>
                      {{/if}}
                    {{else}}
                      <div class="alert alert-error">
                        {{i18n "sms.captcha.unavailable"}}
                      </div>
                    {{/if}}
                  {{/if}}

                  <div class="sms-phone-actions">
                    <button
                      type="button"
                      class="btn btn-primary"
                      disabled={{this.sendDisabled}}
                      {{on "click" this.sendCode}}
                    >
                      {{#if this.sending}}
                        {{i18n "sms.sending"}}
                      {{else if this.resendRemaining}}
                        {{i18n "sms.resend_in" seconds=this.resendRemaining}}
                      {{else if this.verifyingCurrent}}
                        {{i18n "sms.send_current_code"}}
                      {{else}}
                        {{i18n "sms.send_code"}}
                      {{/if}}
                    </button>

                    <button
                      type="button"
                      class="btn btn-flat"
                      {{on "click" this.cancelEditing}}
                    >
                      {{i18n "sms.cancel"}}
                    </button>
                  </div>

                  {{#if this.codeSent}}
                    <div class="sms-code-form">
                      <label class="control-label" for="sms-verification-code">
                        {{i18n "sms.code_label"}}
                      </label>
                      <input
                        id="sms-verification-code"
                        class="input-medium"
                        type="text"
                        inputmode="numeric"
                        autocomplete="off"
                        autocapitalize="none"
                        spellcheck="false"
                        data-1p-ignore
                        data-lpignore="true"
                        data-form-type="other"
                        placeholder={{i18n "sms.code_placeholder"}}
                        value={{this.code}}
                        {{on "input" this.onCodeInput}}
                      />

                      <button
                        type="button"
                        class="btn btn-primary"
                        disabled={{this.verifyDisabled}}
                        {{on "click" this.verifyCode}}
                      >
                        {{#if this.verifying}}
                          {{i18n "sms.verifying"}}
                        {{else if this.verifyingCurrent}}
                          {{i18n "sms.verify_current_phone"}}
                        {{else}}
                          {{i18n "sms.verify"}}
                        {{/if}}
                      </button>

                      {{#if this.codeError}}
                        <div
                          class="alert alert-error sms-code-error"
                          role="alert"
                        >
                          {{this.codeError}}
                        </div>
                      {{/if}}
                    </div>
                  {{/if}}
                </div>
              {{/if}}
            {{/if}}
          </div>
        </div>
      {{/if}}
    {{/if}}
  </template>
}
