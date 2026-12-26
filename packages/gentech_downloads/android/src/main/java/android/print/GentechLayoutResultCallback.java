package android.print;

// L44-print-engine: конструкторы LayoutResultCallback и
// WriteResultCallback package-private, поэтому прямой вызов
// PrintDocumentAdapter из пакета приложения не компилируется
// (проверено сборкой #1033). Тот же приём, что у пакета
// flutter_native_html_to_pdf и printing: подкласс живёт в
// пакете android.print и пробрасывает события наружу через
// собственный интерфейс. Системный диалог печати при этом не
// нужен: адаптер WebView сам раскладывает документ на A4 и
// пишет PDF в файл приложения.
public class GentechLayoutResultCallback
        extends PrintDocumentAdapter.LayoutResultCallback {

    public interface Callback {
        void onLayoutFinished(PrintDocumentInfo info, boolean changed);

        void onLayoutFailed(CharSequence error);

        void onLayoutCancelled();
    }

    private final Callback callback;

    public GentechLayoutResultCallback(Callback callback) {
        this.callback = callback;
    }

    @Override
    public void onLayoutFinished(PrintDocumentInfo info, boolean changed) {
        callback.onLayoutFinished(info, changed);
    }

    @Override
    public void onLayoutFailed(CharSequence error) {
        callback.onLayoutFailed(error);
    }

    @Override
    public void onLayoutCancelled() {
        callback.onLayoutCancelled();
    }
}
