public class SignedQuoteSyncJob implements Queueable, Database.AllowsCallouts {
    public void execute(QueueableContext ctx) { SignedQuoteSync.run(null); }
}