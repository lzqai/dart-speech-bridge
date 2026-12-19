# Security and privacy

Use synthetic data when reporting a problem. Keep sensitive details out of public issues. Use a private channel listed by the maintainer at [lzqai.com](https://lzqai.com/) to arrange a report. Include the SDK version and an offline reproduction. If a credential was exposed, revoke it with its issuer.

## Before connecting a real service

- Keep long-lived keys in a trusted service. Callback injection alone does not protect secrets embedded in a browser or mobile app.
- Obtain permission to process audio and text. Transcription sends recorded audio. Translation sends text and language settings. The Gemini adapter substitutes temporary segment aliases and batch tags for local identifiers. The content itself may still contain personal data.
- Use a trusted HTTP client. Disable body and authorization logging in host middleware. The adapters request that redirects be disabled. Browser behavior can differ.
- Treat job identifiers and transcripts as sensitive. Scope stored handles to the correct service account. Delete them when no longer needed.
- A timeout can leave a submission in an unknown state. Check the provider before resending. A failed multi-batch translation may already have billed earlier batches.
- Validate recording sizes and limit polling in the calling application. Providers have their own availability, retention and billing policies. The library does not manage consent, retention or payment.
