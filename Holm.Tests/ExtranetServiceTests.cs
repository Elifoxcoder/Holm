using System;
using System.Collections.Generic;
using System.Linq;
using WinNotch;
using WinNotch.Sharing;
using Xunit;

namespace Holm.Tests;

public sealed class ExtranetServiceTests
{
    [Fact]
    public void ProtectPassword_RoundTripsAndRejectsEmptyOrCorrupt()
    {
        var origProtect = FriendsService.ProtectKey;
        var origUnprotect = FriendsService.UnprotectKey;
        try
        {
            FriendsService.ProtectKey = (data, entropy) => data.Select((b, i) => (byte)(b ^ entropy[i % entropy.Length])).ToArray();
            FriendsService.UnprotectKey = (data, entropy) => data.Select((b, i) => (byte)(b ^ entropy[i % entropy.Length])).ToArray();

            Assert.Null(ExtranetClient.ProtectPassword(null));
            Assert.Null(ExtranetClient.ProtectPassword(""));
            Assert.Null(ExtranetClient.UnprotectPassword(null));
            Assert.Null(ExtranetClient.UnprotectPassword("not-valid-base64!!!"));

            const string pw = "nH3fgy5aau!D8Ga";
            string? protectedPw = ExtranetClient.ProtectPassword(pw);
            Assert.NotNull(protectedPw);
            Assert.DoesNotContain(pw, protectedPw, StringComparison.Ordinal);
            Assert.Equal(pw, ExtranetClient.UnprotectPassword(protectedPw));
        }
        finally
        {
            FriendsService.ProtectKey = origProtect;
            FriendsService.UnprotectKey = origUnprotect;
        }
    }

    [Fact]
    public void Snapshot_CalculatesTwoIntervalsAndAuthExpired()
    {
        var intervals = new List<ExtranetInterval>
        {
            new(new TimeSpan(7, 51, 0), new TimeSpan(11, 30, 0)),
            new(new TimeSpan(12, 48, 0), null),
        };
        var now = new DateTime(2026, 12, 4, 16, 40, 0);
        var snap = new ExtranetSnapshot(now, intervals, TargetMinutes: 492, SignedIn: true, LunchMinutes: 30);

        Assert.True(snap.IsClockedIn);
        Assert.True(snap.HasTakenLunch);
        Assert.Equal(TimeSpan.FromMinutes(3 * 60 + 39 + 3 * 60 + 52), snap.WorkedAt(now)); // 7h 31m
        Assert.Equal(TimeSpan.FromMinutes(41), snap.RemainingAt(now));
        Assert.Equal(new DateTime(2026, 12, 4, 17, 21, 0), snap.FinishAt(now));
        Assert.False(snap.AuthExpired);

        var expired = new ExtranetSnapshot(now, Array.Empty<ExtranetInterval>(), 492, true, "Extranet session expired (400).", 30, AuthExpired: true);
        Assert.True(expired.AuthExpired);
    }
}
