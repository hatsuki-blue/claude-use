using System;

namespace ClaudeUsageMonitor
{
    /// <summary>
    /// 次に問い合わせる時刻を決める。
    /// 使用量の問い合わせは、多すぎるとサーバーに断られる。基準は公開されていないが、5 分に 5 回ほどで断られ、
    /// 解除まで 5 分ほどかかるという報告がある。回数は同じアカウントの Claude Code と共有なので、
    /// 断られたら選ばれた間隔より控えめにし、しばらく断られなければ戻す。
    /// </summary>
    public sealed class RefreshSchedule
    {
        /// <summary>
        /// 下限の間隔 (分)。断られるたびに次の段へ進む。
        /// Claude Code は前回の取得から 60 秒たつまで手元の値を返すので、1 分より短くしても意味がない。
        /// </summary>
        private static readonly int[] Floors = { 1, 2, 3, 5 };

        private const int TemporaryRetryMinutes = 5;
        private const int LongestRetryMinutes = 30;
        private static readonly TimeSpan RecentSuccess = TimeSpan.FromMinutes(10);
        private static readonly TimeSpan RecoverAfter = TimeSpan.FromHours(1);

        private int _step;
        private DateTime _steppedAt;
        private DateTime _finishedAt = DateTime.MinValue;
        private DateTime _succeededAt = DateTime.MinValue;
        private TimeSpan? _retryAfter;
        private int _failures;
        private bool _refused;

        /// <summary>問い合わせが終わるたびに呼ぶ。</summary>
        public void Finished(FetchStatus status, int intervalMinutes, DateTime utcNow)
        {
            _finishedAt = utcNow;
            if (status == FetchStatus.Ok)
            {
                _failures = 0;
                _retryAfter = null;
                _succeededAt = utcNow;
                if (_step > 0 && utcNow - _steppedAt >= RecoverAfter)
                {
                    _step--;
                    _steppedAt = utcNow;
                }
                return;
            }

            _failures++;
            var temporary = status == FetchStatus.Unavailable;
            if (_failures == 1)
            {
                // 直前まで取れていたのなら、通信の問題ではなく断られたとみなす
                _refused = temporary && utcNow - _succeededAt < RecentSuccess;
                if (_refused) SlowDown(intervalMinutes, utcNow);
            }

            // 断られたときは、すぐ聞き直しても断られるだけなので待つ。
            // それ以外は、PC の起動直後などでまだ通信できないときに早く復帰できるよう、1 分から倍々に延ばす
            var longest = temporary ? TemporaryRetryMinutes : LongestRetryMinutes;
            _retryAfter = TimeSpan.FromMinutes(_refused
                ? TemporaryRetryMinutes
                : Math.Min(longest, Math.Pow(2, Math.Min(_failures - 1, 5))));
        }

        private void SlowDown(int intervalMinutes, DateTime utcNow)
        {
            var pace = Pace(intervalMinutes);
            while (_step < Floors.Length - 1 && Floors[_step] <= pace) _step++;
            _steppedAt = utcNow;
        }

        /// <param name="expired">手元の値がリセット時刻を過ぎているか。過ぎていれば、選ばれた間隔を待たずに取り直す。</param>
        public bool IsDue(int intervalMinutes, bool expired, DateTime utcNow)
        {
            var wait = _retryAfter ?? TimeSpan.FromMinutes(expired ? Floors[_step] : Pace(intervalMinutes));
            // 時計が戻されたときも止まらないようにする
            return utcNow - _finishedAt >= wait || utcNow < _finishedAt;
        }

        /// <summary>今の間隔 (分)。断られたあとは、選ばれた間隔より長くなることがある。</summary>
        public int Pace(int intervalMinutes) => Math.Max(intervalMinutes, Floors[_step]);

        /// <summary>
        /// 予定より 10 分以上新しい値が取れていないか。
        /// 断られるのは珍しくなく、たいてい次の問い合わせで取れるので、それまでは問題として扱わない。
        /// </summary>
        public static bool IsLate(DateTime fetchedAt, int intervalMinutes, DateTime utcNow) =>
            utcNow - fetchedAt > TimeSpan.FromMinutes(intervalMinutes + 10);
    }
}
