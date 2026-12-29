// Passkeys. macOS keeps its own passkeys to browsers that Apple has approved one by one, so Blank keeps its own, in the security
// chip of the Mac. This stands between the page and Blank. It decides nothing: Passkeys.swift checks which site is asking.
(() => {
  const port = window.webkit?.messageHandlers?.blankPasskeys;
  if (location.protocol !== "https:" || !port || !window.CredentialsContainer || !window.PublicKeyCredential) return;
  const post = port.postMessage.bind(port), own = { create: CredentialsContainer.prototype.create, get: CredentialsContainer.prototype.get };
  const bytes = data => ArrayBuffer.isView(data) ? new Uint8Array(data.buffer, data.byteOffset, data.byteLength) : new Uint8Array(data);
  const to64 = data => { let text = ""; for (const one of bytes(data)) text += String.fromCharCode(one); return btoa(text).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, ""); };
  const from64 = text => Uint8Array.from(atob(text.replace(/-/g, "+").replace(/_/g, "/")), one => one.charCodeAt(0)).buffer;
  const make = (kind, values) => Object.create(kind.prototype, Object.fromEntries(Object.entries(values).map(([name, value]) => [name, { value, enumerable: typeof value !== "function" }])));
  const ids = list => [...(list ?? [])].filter(one => one.type === "public-key").map(one => to64(one.id));

  const ask = (message, signal) => new Promise((done, fail) => {
    if (signal?.aborted) return fail(signal.reason);
    const id = crypto.randomUUID(), stop = () => { post({ kind: "cancel", id }); fail(signal.reason); };
    signal?.addEventListener("abort", stop, { once: true });
    post({ ...message, id }).then(answer => answer?.error ? fail(new DOMException(answer.text, answer.error)) : done(answer), () => fail(new DOMException("This isn't allowed here.", "NotAllowedError")))
      .finally(() => signal?.removeEventListener("abort", stop));
  });

  async function create(options) {
    const want = options?.publicKey;
    if (!want) return own.create.call(this, options);
    if (!want.challenge || !want.rp || !want.user?.id || !want.pubKeyCredParams) throw new TypeError("The passkey options are incomplete.");
    const kinds = [...want.pubKeyCredParams].map(one => one.alg), choice = want.authenticatorSelection ?? {};
    const got = await ask({ kind: "create", site: want.rp.id ?? null, challenge: to64(want.challenge), user: to64(want.user.id), name: String(want.user.name ?? ""), display: String(want.user.displayName ?? ""),
      kinds: kinds.length ? kinds : [-7], known: ids(want.excludeCredentials), attachment: choice.authenticatorAttachment ?? null }, options.signal);
    const more = want.extensions?.credProps ? { credProps: { rk: true } } : {}, client = from64(got.client), object = from64(got.object), rawId = from64(got.id);
    return make(PublicKeyCredential, {
      id: got.id, rawId, type: "public-key", authenticatorAttachment: "platform", getClientExtensionResults: () => more,
      response: make(AuthenticatorAttestationResponse, { clientDataJSON: client, attestationObject: object, getAuthenticatorData: () => from64(got.auth), getPublicKey: () => from64(got.key), getPublicKeyAlgorithm: () => -7, getTransports: () => ["internal"] }),
      toJSON: () => ({ id: got.id, rawId: got.id, type: "public-key", authenticatorAttachment: "platform", clientExtensionResults: more,
        response: { clientDataJSON: got.client, attestationObject: got.object, authenticatorData: got.auth, publicKey: got.key, publicKeyAlgorithm: -7, transports: ["internal"] } })
    });
  }
  async function get(options) {
    const want = options?.publicKey;
    if (!want) return own.get.call(this, options);
    if (!want.challenge) throw new TypeError("The passkey options are incomplete.");
    if (options.mediation === "silent") return null;
    // Asked for in the background, to show between saved names. Blank doesn't do that, so this waits until the page gives up.
    if (options.mediation === "conditional") return new Promise((_, fail) => { const signal = options.signal; if (signal?.aborted) fail(signal.reason); signal?.addEventListener("abort", () => fail(signal.reason), { once: true }); });
    const got = await ask({ kind: "get", site: want.rpId ?? null, challenge: to64(want.challenge), known: ids(want.allowCredentials) }, options.signal);
    return make(PublicKeyCredential, {
      id: got.id, rawId: from64(got.id), type: "public-key", authenticatorAttachment: "platform", getClientExtensionResults: () => ({}),
      response: make(AuthenticatorAssertionResponse, { clientDataJSON: from64(got.client), authenticatorData: from64(got.auth), signature: from64(got.signature), userHandle: from64(got.user) }),
      toJSON: () => ({ id: got.id, rawId: got.id, type: "public-key", authenticatorAttachment: "platform", clientExtensionResults: {},
        response: { clientDataJSON: got.client, authenticatorData: got.auth, signature: got.signature, userHandle: got.user } })
    });
  }
  const set = (place, name, value) => Object.defineProperty(place, name, { value, writable: true, enumerable: true, configurable: true });
  const able = () => post({ kind: "able", id: "" }).then(answer => answer?.able === true, () => false);
  set(CredentialsContainer.prototype, "create", create);
  set(CredentialsContainer.prototype, "get", get);
  set(PublicKeyCredential, "isUserVerifyingPlatformAuthenticatorAvailable", able);
  set(PublicKeyCredential, "isConditionalMediationAvailable", async () => false);
  set(PublicKeyCredential, "getClientCapabilities", async () => { const yes = await able(); return { conditionalCreate: false, conditionalGet: false, hybridTransport: false, passkeyPlatformAuthenticator: yes, relatedOrigins: false, userVerifyingPlatformAuthenticator: yes }; });
})();
