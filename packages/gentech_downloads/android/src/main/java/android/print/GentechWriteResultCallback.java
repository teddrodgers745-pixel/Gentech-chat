package android.print;

// L44-print-engine: см. GentechLayoutResultCallback — подкласс
// в пакете android.print ради package-private конструктора.
public class GentechWriteResultCallback
        extends PrintDocumentAdapter.WriteResultCallback {

    public interface Callback {
        void onWriteFinished(PageRange[] pages);

        void onWriteFailed(CharSequence error);

        void onWriteCancelled();
    }

    private final Callback callback;

    public GentechWriteResultCallback(Callback callback) {
        this.callback = callback;
    }

    @Override
    public void onWriteFinished(PageRange[] pages) {
        callback.onWriteFinished(pages);
    }

    @Override
    public void onWriteFailed(CharSequence error) {
        callback.onWriteFailed(error);
    }

    @Override
    public void onWriteCancelled() {
        callback.onWriteCancelled();
    }
}
