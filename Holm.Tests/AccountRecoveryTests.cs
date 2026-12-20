using System.Security.Cryptography;
using WinNotch.Account;

namespace WinNotch.Tests;

public class AccountRecoveryTests
{
    [Fact]
    public void Min_password_is_eight_characters()
    {
        Assert.Equal(8, AccountKeys.MinPassword);
    }

    [Fact]
    public void Generated_recovery_codes_have_expected_format_and_alphabet()
    {
        for (int i = 0; i < 20; i++)
        {
            string code = RecoveryCode.Generate();
            Assert.StartsWith("HN-REC-", code);
            Assert.Equal(31, code.Length); // "HN-REC-" (7) + 20 chars + 4 hyphens
            Assert.True(RecoveryCode.TryNormalize(code, out string normalized));
            Assert.Equal(20, normalized.Length);
            Assert.All(normalized, c => Assert.Contains(c, RecoveryCode.Alphabet));
            Assert.Equal(code, RecoveryCode.Format(normalized));
        }
    }

    [Fact]
    public void Normalization_strips_spaces_hyphens_prefix_and_uppercases()
    {
        const string canonical = "23456789ABCDEFGHJKLM";
        string formatted = "HN-REC-2345-6789-ABCD-EFGH-JKLM";
        Assert.True(RecoveryCode.TryNormalize(formatted, out string n1));
        Assert.True(RecoveryCode.TryNormalize("  hn-rec-2345 6789 abcd efgh jklm  ", out string n2));
        Assert.True(RecoveryCode.TryNormalize("hnrec23456789abcdefghjklm", out string n3));
        Assert.True(RecoveryCode.TryNormalize("2345-6789-abcd-efgh-jklm", out string n4));
        Assert.Equal(canonical, n1);
        Assert.Equal(canonical, n2);
        Assert.Equal(canonical, n3);
        Assert.Equal(canonical, n4);

        Assert.False(RecoveryCode.TryNormalize("", out _));
        Assert.False(RecoveryCode.TryNormalize("HN-REC-0000-0000-0000-0000-0000", out _)); // '0' not in alphabet
        Assert.False(RecoveryCode.TryNormalize("HN-REC-1111-IIII-OOOO-2222-3333", out _)); // 1/I/O not in alphabet
        Assert.False(RecoveryCode.TryNormalize("HN-REC-2345-6789", out _)); // too short
    }

    [Fact]
    public void Recovery_keys_are_deterministic_and_bound_to_email_and_code()
    {
        const string code = "HN-REC-2345-6789-ABCD-EFGH-JKLM";
        using var k1 = RecoveryKeys.Derive("Lena@Example.com ", code);
        using var k2 = RecoveryKeys.Derive("lena@example.com", "2345 6789 abcd efgh jklm");
        using var wrongEmail = RecoveryKeys.Derive("other@example.com", code);
        using var wrongCode = RecoveryKeys.Derive("lena@example.com", "HN-REC-2345-6789-ABCD-EFGH-JKLN");

        Assert.Equal(43, k1.RecoveryAuth.Length); // 32 bytes base64url
        Assert.Equal(k1.RecoveryAuth, k2.RecoveryAuth);
        Assert.NotEqual(k1.RecoveryAuth, wrongEmail.RecoveryAuth);
        Assert.NotEqual(k1.RecoveryAuth, wrongCode.RecoveryAuth);
        Assert.Throws<FormatException>(() => RecoveryKeys.Derive("lena@example.com", "not-a-code"));
    }

    [Fact]
    public void Recovery_vault_roundtrips_and_rejects_wrong_code_email_or_uid()
    {
        const string code = "HN-REC-2345-6789-ABCD-EFGH-JKLM";
        using var rec = RecoveryKeys.Derive("lena@example.com", code);
        byte[] dataKey = AccountVault.NewDataKey();
        string wrapped = AccountVault.WrapRecoveryKey(rec, "uid-123", dataKey);

        Assert.StartsWith("v1.", wrapped);
        Assert.Equal(dataKey, AccountVault.UnwrapRecoveryKey(rec, "uid-123", wrapped));

        using var wrongUidKeys = RecoveryKeys.Derive("lena@example.com", code);
        Assert.ThrowsAny<CryptographicException>(() => AccountVault.UnwrapRecoveryKey(wrongUidKeys, "uid-999", wrapped));

        using var wrongEmail = RecoveryKeys.Derive("other@example.com", code);
        Assert.ThrowsAny<CryptographicException>(() => AccountVault.UnwrapRecoveryKey(wrongEmail, "uid-123", wrapped));

        using var wrongCode = RecoveryKeys.Derive("lena@example.com", "HN-REC-9999-8888-7777-6666-5555");
        Assert.ThrowsAny<CryptographicException>(() => AccountVault.UnwrapRecoveryKey(wrongCode, "uid-123", wrapped));
    }
}
