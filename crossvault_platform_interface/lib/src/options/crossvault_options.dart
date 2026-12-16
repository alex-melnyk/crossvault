/// Base class for platform-specific options.
///
/// Each platform has its own subclass: `IOSOptions`, `MacOSOptions`,
/// `AndroidOptions`, `WindowsOptions`, `LinuxOptions` and `WebOptions`.
///
/// Fields that were not passed to the constructor are "unset": they read as
/// the documented default, and [merge] lets the other side's set fields win
/// while keeping this side's set fields.
abstract class CrossvaultOptions {
  /// Const constructor for subclasses.
  const CrossvaultOptions();

  /// Merges this options with [other].
  ///
  /// Fields set in [other] override fields in this options. Returns this
  /// options unchanged when [other] is `null` or of another platform.
  CrossvaultOptions merge(CrossvaultOptions? other);

  /// The method-channel arguments for these options, with every default
  /// filled in.
  ///
  /// Keys are listed in `CrossvaultChannel`.
  Map<String, Object?> toChannelArguments() => const {};

  /// Throws `CrossvaultException` with `CrossvaultErrorCode.invalidArgument`
  /// when the combination of options is not allowed.
  void validate() {}
}
