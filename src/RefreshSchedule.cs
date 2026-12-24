using System;

namespace ClaudeUsageMonitor
{
    /// <summary>
    /// 次に問い合わせる時刻を決める。
    /// 使用量の問い合わせは、多すぎるとサーバーに断られる。基準は公開されていないが、30〜60 秒ごとだと断られ、
    /// 解除まで 10 分前後かかったという報告がある。同じアカウントの Claude Code の分も数えられるらしいので、
    /// 断られたら選ばれた間隔より控えめにし、しばらく断られなければ戻す。
    /// </summary>
    public sealed class RefreshSchedule
    {
        /// <summary>
        /// 下限の間隔 (分)。断られるたびに次の段へ進む。
        /// Claude Code は前回の取得から 60 秒たつまで手元の値を返すので、1 分より短くしても意味がない。
        /// </summary>
        private static readonly int[] Floors = { 1, 2, 3, 5 };

        private static readonly TimeSpan RecoverAfter = TimeSpan.FromHours(3);
        private static readonly TimeSpan RecentSuccess = TimeSpan.FromMinutes(10);

        /// <summary>
        /// 失敗したあとに待つ時間の上限 (分)。解除までの時間は 12 分ほどまで報告されている。
        /// それより長くしておけば、断られるたびに制限が延ばされる場合も抜け出せる。
        /// </summary>
        private const int LongestRetryMinutes = 15;

        private int _step;
        private DateTime _steppedAt;
        private DateTime _finishedAt = DateTime.MinValue;
        private DateTime _succeededAt = DateTime.MinValue;

        /// <summary>失敗が続き始めた時刻。取れているあいだは null。</summary>
        private DateTime? _failingSince;
        private bool _refused;

        /// <summary>問い合わせが終わるたびに呼ぶ。</summary>
        public void Finished(FetchStatus status, int intervalMinutes, DateTime utcNow)
        {
            _finishedAt = utcNow;
            if (status == FetchStatus.Ok)
            {
                _failingSince = null;
                _succeededAt = utcNow;
                if (_step == 0 || utcNow - _steppedAt < RecoverAfter) return;
                _step--;
                _steppedAt = utcNow;
            }
            else if (_failingSince == null)
            {
                _failingSince = utcNow;
                // 直前まで取れていたのなら、通信の問題ではなく断られたとみなす
                _refused = status == FetchStatus.Unavailable && utcNow - _succeededAt < RecentSuccess;
                if (!_refused) return;
                var pace = Pace(intervalMinutes);
                while (_step < Floors.Length - 1 && Floors[_step] <= pace) _step++;
                _steppedAt = utcNow;
            }
        }

        /// <param name="expired">手元の値がリセット時刻を過ぎているか。過ぎていれば、選ばれた間隔を待たずに取り直す。</param>
        public bool IsDue(int intervalMinutes, bool expired, DateTime utcNow)
        {
            var wait = _failingSince is { } since ? RetryMinutes(_finishedAt - since)
                : expired ? Floors[_step]
                : Pace(intervalMinutes);
            // 時計が戻されたときも止まらないようにする
            return utcNow - _finishedAt >= TimeSpan.FromMinutes(wait) || utcNow < _finishedAt;
        }

        /// <summary>
        /// 失敗が続いている時間と同じだけ待つ。待ち時間は倍々に延びる。
        /// 断られたときは、すぐ聞き直しても断られるだけなので 5 分から、
        /// それ以外は、PC の起動直後などでまだ通信できないだけかもしれないので 1 分から始める。
        /// </summary>
        private double RetryMinutes(TimeSpan failing) =>
            Math.Min(LongestRetryMinutes, Math.Max(_refused ? 5 : 1, failing.TotalMinutes));

        /// <summary>今の間隔 (分)。断られたあとは、選ばれた間隔より長くなることがある。</summary>
        public int Pace(int intervalMinutes) => Math.Max(intervalMinutes, Floors[_step]);

        /// <summary>
        /// 予定より 15 分以上、新しい値を取れていないか。
        /// 断られるのは珍しくなく、たいてい 1、2 回取り直せば取れるので、それまでは問題として扱わない。
        /// </summary>
        public static bool IsLate(DateTime fetchedAt, int intervalMinutes, DateTime utcNow) =>
            utcNow - fetchedAt > TimeSpan.FromMinutes(intervalMinutes + 15);
    }
}
