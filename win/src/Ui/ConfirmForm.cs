using System;
using System.Drawing;
using System.Windows.Forms;

namespace Mark
{
    /// <summary>Visible confirmation before anything destructive. Auto-cancels after 20 seconds.</summary>
    public sealed class ConfirmForm : Form
    {
        readonly Timer _tick = new Timer { Interval = 1000 };
        int _left = 20;
        readonly Label _count;
        bool _ok;

        ConfirmForm(string title, string detail)
        {
            Text = "تأكيد";
            FormBorderStyle = FormBorderStyle.FixedDialog;
            StartPosition = FormStartPosition.CenterScreen;
            TopMost = true;
            MinimizeBox = false;
            MaximizeBox = false;
            ShowInTaskbar = true;
            Size = new Size(520, 240);
            BackColor = Color.FromArgb(16, 16, 18);
            ForeColor = Color.FromArgb(235, 225, 195);
            Font = Fonts.Get(13f);
            RightToLeft = RightToLeft.Yes;

            var t = new Label
            {
                Text = title, Location = new Point(20, 18), AutoSize = true,
                Font = Fonts.Get(16f, true), ForeColor = Draw.Gold
            };
            Controls.Add(t);

            var d = new Label
            {
                Text = detail, Location = new Point(20, 56), Size = new Size(470, 90),
                Font = Fonts.Get(13f), ForeColor = Color.FromArgb(225, 220, 205)
            };
            Controls.Add(d);

            var yes = new Button
            {
                Text = "موافق", Location = new Point(20, 158), Size = new Size(160, 44),
                FlatStyle = FlatStyle.Flat, BackColor = Color.FromArgb(40, 34, 22),
                ForeColor = Color.FromArgb(240, 220, 160), Font = Fonts.Get(14f, true)
            };
            yes.Click += (s, e) => { _ok = true; Close(); };
            Controls.Add(yes);

            var no = new Button
            {
                Text = "إلغاء", Location = new Point(200, 158), Size = new Size(160, 44),
                FlatStyle = FlatStyle.Flat, BackColor = Color.FromArgb(34, 26, 26),
                ForeColor = Color.FromArgb(230, 190, 190), Font = Fonts.Get(14f, true)
            };
            no.Click += (s, e) => { _ok = false; Close(); };
            Controls.Add(no);

            _count = new Label
            {
                Text = "هيتلغي لوحده بعد 20 ثانية", Location = new Point(372, 172), AutoSize = true,
                Font = Fonts.Get(10.5f), ForeColor = Color.FromArgb(150, 145, 130)
            };
            Controls.Add(_count);

            _tick.Tick += (s, e) =>
            {
                _left--;
                _count.Text = "هيتلغي لوحده بعد " + _left + " ثانية";
                if (_left <= 0) { _ok = false; Close(); }
            };
            _tick.Start();
            AcceptButton = yes;
            CancelButton = no;
        }

        public static bool Ask(IWin32Window owner, string title, string detail)
        {
            using var f = new ConfirmForm(title, detail);
            if (owner is Form fo && fo.IsHandleCreated && fo.Visible) f.ShowDialog(owner);
            else f.ShowDialog();
            return f._ok;
        }
    }
}
