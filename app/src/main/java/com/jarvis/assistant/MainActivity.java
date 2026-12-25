package com.jarvis.assistant;

import android.app.Activity;
import android.os.Bundle;
import android.view.Gravity;
import android.widget.LinearLayout;
import android.widget.TextView;

public class MainActivity extends Activity {

    @Override
    protected void onCreate(Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);

        LinearLayout root = new LinearLayout(this);
        root.setOrientation(LinearLayout.VERTICAL);
        root.setGravity(Gravity.CENTER);
        int pad = (int) (24 * getResources().getDisplayMetrics().density);
        root.setPadding(pad, pad, pad, pad);

        TextView title = new TextView(this);
        title.setText("Mark");
        title.setTextSize(28);
        title.setGravity(Gravity.CENTER);

        TextView body = new TextView(this);
        body.setText(getString(R.string.hello) + "\n\nversion " + BuildConfig.VERSION_NAME + " (" + BuildConfig.VERSION_CODE + ")");
        body.setTextSize(16);
        body.setGravity(Gravity.CENTER);
        body.setPadding(0, pad, 0, 0);

        root.addView(title);
        root.addView(body);
        setContentView(root);
    }
}
