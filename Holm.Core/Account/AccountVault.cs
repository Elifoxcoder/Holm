using System;
using System.Security.Cryptography;
using System.Text;
using WinNotch.Sharing;

namespace WinNotch.Account;

// End-to-end encryption for the Holm account.
//
// The password never leaves this computer. From it and the email address Holm derives a master key (PBKDF2-SHA256,
// 600 000 rounds), and from that two keys that have nothing to do with each other (HKDF):
//   - the sign-in key, which the server gets in place of the password, so it can check it but learns nothing that
//     opens the data;
//   - the vault key, which never leaves this computer and opens the account's data key.
// The data key is random, made once per account and kept on the server sealed with the vault key (AES-256-GCM). Every
// piece of synced data is sealed with the data key, bound to the account and the piece's name, so it can't be swapped
// between accounts or sections. Whoever runs the server sees only sealed bytes.
//
// Accounts also get a random Recovery Code (100 bits of entropy) that independently wraps the same data key, so a
// forgotten password can be reset without losing encrypted synced data.

/// <summary>The keys made from an account's email and password.</summary>
public sealed class AccountKeys : IDisposable
{
    public const int MinPassword = 8;
    const int Rounds = 600_000;
    const string Salt = "holm-account-v1:";

    /// <summary>What Firebase gets as the password: base64url of 32 derived bytes.</summary>
    public string SignInSecret { get; }
    /// <summary>Opens the account's data key; never sent anywhere.</summary>
    internal byte[] VaultKey { get; }

    AccountKeys(string signInSecret, byte[] vaultKey)
    {
        SignInSecret = signInSecret;
        VaultKey = vaultKey;
    }

    public void Dispose() => CryptographicOperations.ZeroMemory(VaultKey);

    public static string NormalizeEmail(string email) => email.Trim().Normalize(NormalizationForm.FormC).ToLowerInvariant();

    /// <summary>Slow on purpose (about half a second): run it off the UI thread.</summary>
    public static AccountKeys Derive(string email, string password)
    {
        // NFC: "ä" typed on one system may arrive as a + combining dots on another; both must make the same keys.
        byte[] passwordBytes = Encoding.UTF8.GetBytes(password.Normalize(NormalizationForm.FormC));
        byte[] saltBytes = Encoding.UTF8.GetBytes(Salt + NormalizeEmail(email));
        byte[]? master = null;
        byte[]? signIn = null;
        try
        {
            master = Rfc2898DeriveBytes.Pbkdf2(passwordBytes, saltBytes, Rounds, HashAlgorithmName.SHA256, 32);
            signIn = HKDF.Expand(HashAlgorithmName.SHA256, master, 32, "holm sign-in"u8.ToArray());
            byte[] vault = HKDF.Expand(HashAlgorithmName.SHA256, master, 32, "holm vault"u8.ToArray());
            return new AccountKeys(FriendIdentity.Base64Url(signIn), vault);
        }
        finally
        {
            CryptographicOperations.ZeroMemory(passwordBytes);
            if (master != null) CryptographicOperations.ZeroMemory(master);
            if (signIn != null) CryptographicOperations.ZeroMemory(signIn);
        }
    }
}

/// <summary>Human-readable recovery code: HN-REC-XXXX-XXXX-XXXX-XXXX-XXXX (20 chars, 100 bits entropy).</summary>
public static class RecoveryCode
{
    public const string Alphabet = "23456789ABCDEFGHJKLMNPQRSTUVWXYZ";
    public const int CodeLength = 20;
    public const string Prefix = "HN-REC-";
    const string StrippedPrefix = "HNREC";

    public static string Generate()
    {
        Span<char> chars = stackalloc char[CodeLength];
        for (int i = 0; i < CodeLength; i++)
            chars[i] = Alphabet[RandomNumberGenerator.GetInt32(Alphabet.Length)];
        return Format(new string(chars));
    }

    public static string Normalize(string code)
    {
        var sb = new StringBuilder(code.Length);
        foreach (char c in code)
        {
            if (char.IsWhiteSpace(c) || c == '-') continue;
            sb.Append(char.ToUpperInvariant(c));
        }
        string s = sb.ToString();
        if (s.StartsWith(StrippedPrefix, StringComparison.Ordinal)) s = s[StrippedPrefix.Length..];
        return s;
    }

    public static bool TryNormalize(string? code, out string normalized)
    {
        normalized = "";
        if (string.IsNullOrWhiteSpace(code)) return false;
        string candidate = Normalize(code);
        if (candidate.Length != CodeLength) return false;
        foreach (char c in candidate)
            if (!Alphabet.Contains(c)) return false;
        normalized = candidate;
        return true;
    }

    public static string Format(string normalized)
    {
        if (normalized.Length != CodeLength) throw new ArgumentException("Normalized recovery code must be 20 characters.", nameof(normalized));
        return $"{Prefix}{normalized[..4]}-{normalized[4..8]}-{normalized[8..12]}-{normalized[12..16]}-{normalized[16..20]}";
    }
}

/// <summary>The keys made from an account's email and recovery code.</summary>
public sealed class RecoveryKeys : IDisposable
{
    const int Rounds = 200_000;
    const string Salt = "holm-recovery-v1:";

    /// <summary>Sent to the server to prove knowledge of the recovery code: base64url of 32 derived bytes.</summary>
    public string RecoveryAuth { get; }
    /// <summary>Opens the account's data key via recoveryVault; never sent anywhere.</summary>
    internal byte[] RecoveryVaultKey { get; }

    RecoveryKeys(string recoveryAuth, byte[] recoveryVaultKey)
    {
        RecoveryAuth = recoveryAuth;
        RecoveryVaultKey = recoveryVaultKey;
    }

    public void Dispose() => CryptographicOperations.ZeroMemory(RecoveryVaultKey);

    public static RecoveryKeys Derive(string email, string code)
    {
        if (!RecoveryCode.TryNormalize(code, out string normalized))
            throw new FormatException("Invalid recovery code.");
        byte[] codeBytes = Encoding.UTF8.GetBytes(normalized);
        byte[] saltBytes = Encoding.UTF8.GetBytes(Salt + AccountKeys.NormalizeEmail(email));
        byte[]? master = null;
        byte[]? auth = null;
        try
        {
            master = Rfc2898DeriveBytes.Pbkdf2(codeBytes, saltBytes, Rounds, HashAlgorithmName.SHA256, 32);
            auth = HKDF.Expand(HashAlgorithmName.SHA256, master, 32, "holm recovery auth"u8.ToArray());
            byte[] vault = HKDF.Expand(HashAlgorithmName.SHA256, master, 32, "holm recovery vault"u8.ToArray());
            return new RecoveryKeys(FriendIdentity.Base64Url(auth), vault);
        }
        finally
        {
            CryptographicOperations.ZeroMemory(codeBytes);
            if (master != null) CryptographicOperations.ZeroMemory(master);
            if (auth != null) CryptographicOperations.ZeroMemory(auth);
        }
    }
}

/// <summary>Sealing and opening the account's data with AES-256-GCM. Sealed text is "v1." and base64url(nonce|tag|data).</summary>
public static class AccountVault
{
    const string Prefix = "v1.";
    const int NonceSize = 12, TagSize = 16;

    public static byte[] NewDataKey() => RandomNumberGenerator.GetBytes(32);

    /// <summary>The data key, sealed with the vault key for this account (<paramref name="uid"/>).</summary>
    public static string WrapDataKey(AccountKeys keys, string uid, byte[] dataKey) => Seal(keys.VaultKey, dataKey, "vault:" + uid);

    /// <exception cref="CryptographicException">The password is wrong, or the sealed key belongs to another account.</exception>
    public static byte[] UnwrapDataKey(AccountKeys keys, string uid, string wrapped) => Open(keys.VaultKey, wrapped, "vault:" + uid);

    /// <summary>The data key, sealed with the recovery vault key for this account (<paramref name="uid"/>).</summary>
    public static string WrapRecoveryKey(RecoveryKeys keys, string uid, byte[] dataKey) => Seal(keys.RecoveryVaultKey, dataKey, "recovery:" + uid);

    /// <exception cref="CryptographicException">The recovery code is wrong, or the sealed key belongs to another account.</exception>
    public static byte[] UnwrapRecoveryKey(RecoveryKeys keys, string uid, string wrapped) => Open(keys.RecoveryVaultKey, wrapped, "recovery:" + uid);

    /// <summary>One section of the account (settings, friends, …), sealed for this account and this section only.</summary>
    public static string SealSection(byte[] dataKey, string uid, string section, byte[] plain) => Seal(dataKey, plain, $"data:{uid}/{section}");

    /// <exception cref="CryptographicException">The data was changed, or belongs to another account or section.</exception>
    public static byte[] OpenSection(byte[] dataKey, string uid, string section, string sealedText) => Open(dataKey, sealedText, $"data:{uid}/{section}");

    static string Seal(byte[] key, byte[] plain, string context)
    {
        var sealedBytes = new byte[NonceSize + TagSize + plain.Length];
        RandomNumberGenerator.Fill(sealedBytes.AsSpan(0, NonceSize));
        using (var aes = new AesGcm(key, TagSize))
            aes.Encrypt(sealedBytes.AsSpan(0, NonceSize), plain, sealedBytes.AsSpan(NonceSize + TagSize), sealedBytes.AsSpan(NonceSize, TagSize),
                        Encoding.UTF8.GetBytes(context));
        return Prefix + FriendIdentity.Base64Url(sealedBytes);
    }

    static byte[] Open(byte[] key, string sealedText, string context)
    {
        if (!sealedText.StartsWith(Prefix, StringComparison.Ordinal)) throw new CryptographicException("Unknown format.");
        byte[] sealedBytes;
        try { sealedBytes = FriendIdentity.FromBase64Url(sealedText[Prefix.Length..]); }
        catch (FormatException ex) { throw new CryptographicException("Damaged.", ex); }
        if (sealedBytes.Length < NonceSize + TagSize) throw new CryptographicException("Too short.");
        var plain = new byte[sealedBytes.Length - NonceSize - TagSize];
        using (var aes = new AesGcm(key, TagSize))
            aes.Decrypt(sealedBytes.AsSpan(0, NonceSize), sealedBytes.AsSpan(NonceSize + TagSize), sealedBytes.AsSpan(NonceSize, TagSize), plain,
                        Encoding.UTF8.GetBytes(context));
        return plain;
    }
}
