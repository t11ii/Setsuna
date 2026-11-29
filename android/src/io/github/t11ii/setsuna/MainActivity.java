package io.github.t11ii.setsuna;

import android.app.Activity;
import android.app.AlertDialog;
import android.content.ActivityNotFoundException;
import android.content.ContentResolver;
import android.content.Intent;
import android.content.res.ColorStateList;
import android.graphics.Color;
import android.graphics.Insets;
import android.graphics.Typeface;
import android.net.Uri;
import android.os.Build;
import android.os.Bundle;
import android.text.InputType;
import android.text.TextUtils;
import android.view.DisplayCutout;
import android.view.Gravity;
import android.view.KeyEvent;
import android.view.View;
import android.view.Window;
import android.view.WindowInsets;
import android.view.WindowInsetsController;
import android.view.WindowManager;
import android.view.inputmethod.EditorInfo;
import android.widget.Button;
import android.widget.EditText;
import android.widget.FrameLayout;
import android.widget.LinearLayout;
import android.widget.ProgressBar;
import android.widget.TextView;
import android.widget.Toast;

public final class MainActivity extends Activity implements PdfView.Events {
    private static final int PICK_PDF = 101;
    private static final int CHROME = Color.rgb(35, 39, 43);
    private static final int INK = Color.rgb(242, 244, 244);
    private static final int SECONDARY = Color.rgb(189, 197, 200);
    private static final int ACCENT = Color.rgb(165, 225, 211);

    private PdfView reader;
    private Button pageButton, emptyOpen;
    private LinearLayout messagePanel;
    private TextView heading, explanation;
    private ProgressBar progress, toolbarProgress;

    @Override protected void onCreate(Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);
        requestWindowFeature(Window.FEATURE_NO_TITLE);
        LinearLayout root = new LinearLayout(this);
        root.setOrientation(LinearLayout.VERTICAL);
        root.setBackgroundColor(CHROME);

        LinearLayout toolbar = new LinearLayout(this);
        toolbar.setGravity(Gravity.CENTER_VERTICAL);
        toolbar.setPadding(dp(16), 0, dp(4), 0);
        toolbar.setMinimumHeight(dp(54));
        toolbar.setBackgroundColor(CHROME);
        root.addView(toolbar, new LinearLayout.LayoutParams(-1, -2));

        TextView title = text("Setsuna", 21, INK);
        title.setTypeface(Typeface.create("sans-serif-medium", Typeface.NORMAL));
        title.setSingleLine(true);
        title.setEllipsize(TextUtils.TruncateAt.END);
        toolbar.addView(title, new LinearLayout.LayoutParams(0, -2, 1));

        toolbarProgress = spinner();
        toolbarProgress.setContentDescription("Opening PDF");
        toolbarProgress.setVisibility(View.GONE);
        toolbar.addView(toolbarProgress, new LinearLayout.LayoutParams(dp(20), dp(20)));

        pageButton = button("");
        pageButton.setVisibility(View.GONE);
        pageButton.setOnClickListener(view -> showPageJump());
        toolbar.addView(pageButton, new LinearLayout.LayoutParams(-2, -2));
        Button open = button("Open");
        open.setContentDescription("Open");
        open.setOnClickListener(view -> pickPdf());
        toolbar.addView(open, new LinearLayout.LayoutParams(-2, -2));

        FrameLayout surface = new FrameLayout(this);
        surface.setBackgroundColor(PdfView.SURFACE);
        root.addView(surface, new LinearLayout.LayoutParams(-1, 0, 1));
        reader = new PdfView(this, this);
        surface.addView(reader, new FrameLayout.LayoutParams(-1, -1));

        messagePanel = new LinearLayout(this);
        messagePanel.setOrientation(LinearLayout.VERTICAL);
        messagePanel.setGravity(Gravity.CENTER);
        messagePanel.setPadding(dp(24), dp(12), dp(24), dp(12));
        surface.addView(messagePanel, new FrameLayout.LayoutParams(-1, -2, Gravity.CENTER));

        progress = spinner();
        messagePanel.addView(progress, new LinearLayout.LayoutParams(dp(26), dp(26)));
        heading = text("", 24, INK);
        heading.setTypeface(Typeface.create("sans-serif-medium", Typeface.NORMAL));
        heading.setGravity(Gravity.CENTER);
        LinearLayout.LayoutParams headingLayout = new LinearLayout.LayoutParams(-1, -2);
        headingLayout.topMargin = dp(10);
        messagePanel.addView(heading, headingLayout);
        explanation = text("", 15, SECONDARY);
        explanation.setGravity(Gravity.CENTER);
        LinearLayout.LayoutParams detailLayout = new LinearLayout.LayoutParams(-1, -2);
        detailLayout.topMargin = dp(6);
        messagePanel.addView(explanation, detailLayout);
        emptyOpen = button("Open PDF");
        emptyOpen.setOnClickListener(view -> pickPdf());
        LinearLayout.LayoutParams actionLayout = new LinearLayout.LayoutParams(-2, -2);
        actionLayout.topMargin = dp(12);
        messagePanel.addView(emptyOpen, actionLayout);
        setContentView(root);
        applyInsets(root);
        root.requestApplyInsets();

        showPanel("Read a PDF", "Choose a PDF from your device to start reading.", false);
        Bundle saved = savedInstanceState == null ? null : savedInstanceState.getBundle("reader");
        if (saved != null) reader.restoreState(saved);
        else handleIntent(getIntent());
    }

    private int dp(int value) {
        return Math.round(value * getResources().getDisplayMetrics().density);
    }

    private TextView text(String value, int size, int color) {
        TextView view = new TextView(this);
        view.setText(value);
        view.setTextSize(size);
        view.setTextColor(color);
        return view;
    }

    private Button button(String label) {
        Button button = new Button(this, null, android.R.attr.borderlessButtonStyle);
        button.setText(label);
        button.setTextColor(ACCENT);
        button.setAllCaps(false);
        button.setMinWidth(dp(48));
        button.setMinimumWidth(dp(48));
        button.setMinimumHeight(dp(48));
        button.setMinHeight(dp(48));
        button.setPadding(dp(12), dp(4), dp(12), dp(4));
        return button;
    }

    private ProgressBar spinner() {
        ProgressBar bar = new ProgressBar(this, null, android.R.attr.progressBarStyleSmall);
        bar.setIndeterminateTintList(ColorStateList.valueOf(ACCENT));
        return bar;
    }

    @SuppressWarnings("deprecation")
    private void applyInsets(View root) {
        Window window = getWindow();
        window.setStatusBarColor(CHROME);
        window.setNavigationBarColor(CHROME);
        if (Build.VERSION.SDK_INT >= 30) {
            window.setDecorFitsSystemWindows(false);
            WindowInsetsController controller = window.getInsetsController();
            if (controller != null) controller.setSystemBarsAppearance(0,
                    WindowInsetsController.APPEARANCE_LIGHT_STATUS_BARS
                            | WindowInsetsController.APPEARANCE_LIGHT_NAVIGATION_BARS);
        } else {
            window.getDecorView().setSystemUiVisibility(View.SYSTEM_UI_FLAG_LAYOUT_STABLE
                    | View.SYSTEM_UI_FLAG_LAYOUT_FULLSCREEN | View.SYSTEM_UI_FLAG_LAYOUT_HIDE_NAVIGATION);
        }
        root.setOnApplyWindowInsetsListener((view, insets) -> {
            if (Build.VERSION.SDK_INT >= 30) {
                Insets safe = insets.getInsets(WindowInsets.Type.systemBars() | WindowInsets.Type.displayCutout());
                view.setPadding(safe.left, safe.top, safe.right, safe.bottom);
            } else {
                int left = insets.getSystemWindowInsetLeft(), right = insets.getSystemWindowInsetRight();
                int top = insets.getSystemWindowInsetTop(), bottom = insets.getSystemWindowInsetBottom();
                if (Build.VERSION.SDK_INT >= 28) {
                    DisplayCutout cutout = insets.getDisplayCutout();
                    if (cutout != null) {
                        left = Math.max(left, cutout.getSafeInsetLeft());
                        right = Math.max(right, cutout.getSafeInsetRight());
                        top = Math.max(top, cutout.getSafeInsetTop());
                        bottom = Math.max(bottom, cutout.getSafeInsetBottom());
                    }
                }
                view.setPadding(left, top, right, bottom);
            }
            return insets;
        });
    }

    private void pickPdf() {
        Intent picker = new Intent(Intent.ACTION_OPEN_DOCUMENT)
                .addCategory(Intent.CATEGORY_OPENABLE)
                .setType("application/pdf")
                .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION | Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION);
        try {
            startActivityForResult(picker, PICK_PDF);
        } catch (ActivityNotFoundException error) {
            failed("A document picker is unavailable on this device.", reader.pageCount() > 0);
        }
    }

    @Override protected void onActivityResult(int requestCode, int resultCode, Intent data) {
        super.onActivityResult(requestCode, resultCode, data);
        if (requestCode == PICK_PDF && resultCode == RESULT_OK && data != null) openUri(data);
    }

    @Override protected void onNewIntent(Intent intent) {
        super.onNewIntent(intent);
        setIntent(intent);
        handleIntent(intent);
    }

    private void handleIntent(Intent intent) {
        if (intent != null && Intent.ACTION_VIEW.equals(intent.getAction())) openUri(intent);
    }

    private void openUri(Intent intent) {
        Uri uri = intent.getData();
        if (uri == null || (!ContentResolver.SCHEME_CONTENT.equals(uri.getScheme())
                && !ContentResolver.SCHEME_FILE.equals(uri.getScheme()))) {
            failed("Choose a file from the document picker or share it from a document provider.",
                    reader.pageCount() > 0);
            return;
        }
        reader.open(uri, intent.getFlags(), null);
    }

    private void showPanel(String title, String detail, boolean loading) {
        messagePanel.setVisibility(View.VISIBLE);
        heading.setText(title);
        explanation.setText(detail);
        explanation.setVisibility(detail.isEmpty() ? View.GONE : View.VISIBLE);
        progress.setVisibility(loading ? View.VISIBLE : View.GONE);
        emptyOpen.setVisibility(loading ? View.GONE : View.VISIBLE);
        reader.setImportantForAccessibility(View.IMPORTANT_FOR_ACCESSIBILITY_NO);
    }

    @Override public void opening(boolean showingDocument) {
        if (showingDocument) toolbarProgress.setVisibility(View.VISIBLE);
        else showPanel("Opening PDF…", "", true);
    }

    @Override public void ready() {
        toolbarProgress.setVisibility(View.GONE);
        messagePanel.setVisibility(View.GONE);
        reader.setImportantForAccessibility(View.IMPORTANT_FOR_ACCESSIBILITY_YES);
    }

    @Override public void pageChanged(int page, int total) {
        pageButton.setText((page + 1) + " / " + total);
        pageButton.setContentDescription("Page " + (page + 1) + " of " + total + ". Go to page");
        pageButton.setVisibility(View.VISIBLE);
    }

    @Override public void failed(String reason, boolean showingDocument) {
        toolbarProgress.setVisibility(View.GONE);
        if (showingDocument) {
            new AlertDialog.Builder(this, android.R.style.Theme_Material_Dialog_Alert)
                    .setTitle("Couldn’t open PDF").setMessage(reason)
                    .setPositiveButton("OK", null).show();
        } else {
            pageButton.setVisibility(View.GONE);
            showPanel("Couldn’t open PDF", reason, false);
        }
    }

    private void showPageJump() {
        final int count = reader.pageCount();
        if (count == 0) return;
        AlertDialog.Builder builder = new AlertDialog.Builder(this, android.R.style.Theme_Material_Dialog_Alert);
        final EditText input = new EditText(builder.getContext());
        input.setSingleLine(true);
        input.setInputType(InputType.TYPE_CLASS_NUMBER);
        input.setImeOptions(EditorInfo.IME_ACTION_GO);
        input.setContentDescription("Page number");
        input.setText(Integer.toString(reader.currentPage() + 1));
        input.selectAll();
        FrameLayout field = new FrameLayout(this);
        field.setPadding(dp(24), dp(4), dp(24), 0);
        field.addView(input, new FrameLayout.LayoutParams(-1, -2));

        AlertDialog dialog = builder.setTitle("Go to page").setMessage("Enter a page from 1 to " + count + ".")
                .setView(field).setNegativeButton("Cancel", null).setPositiveButton("Go", null).create();
        Runnable submit = () -> {
            int page;
            try {
                page = Integer.parseInt(input.getText().toString());
            } catch (NumberFormatException error) {
                page = 0;
            }
            if (page < 1 || page > reader.pageCount()) {
                input.setError("Enter a number from 1 to " + reader.pageCount() + ".");
                return;
            }
            reader.goTo(page - 1);
            dialog.dismiss();
        };
        dialog.setOnShowListener(ignored -> {
            dialog.getButton(AlertDialog.BUTTON_POSITIVE).setOnClickListener(view -> submit.run());
            input.requestFocus();
        });
        input.setOnEditorActionListener((view, action, event) -> {
            if (action == EditorInfo.IME_ACTION_GO || (event != null
                    && event.getKeyCode() == KeyEvent.KEYCODE_ENTER && event.getAction() == KeyEvent.ACTION_DOWN)) {
                submit.run();
                return true;
            }
            return false;
        });
        Window window = dialog.getWindow();
        if (window != null) window.setSoftInputMode(WindowManager.LayoutParams.SOFT_INPUT_STATE_ALWAYS_VISIBLE);
        dialog.show();
    }

    @Override protected void onSaveInstanceState(Bundle state) {
        super.onSaveInstanceState(state);
        state.putBundle("reader", reader.saveState());
    }

    @Override protected void onDestroy() {
        reader.destroy();
        super.onDestroy();
    }
}
