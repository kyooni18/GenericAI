/// GenericAI is a provider-neutral facade for commercial and self-hosted AI APIs.
///
/// Providers implement ``AIProvider`` and applications talk only to ``AIClient``.
/// The shared request/response model covers common capabilities while
/// ``AIExtensionRequest`` and ``AIResourceRequest`` preserve provider-specific APIs.
public enum GenericAI {
    public static let version = "0.1.0"
}
