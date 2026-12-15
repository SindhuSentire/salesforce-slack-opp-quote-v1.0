public class SignedQuoteWatcher implements Schedulable {
    public static final String JOB_PREFIX = 'Voltline Signed Quote Watcher';

    public void execute(SchedulableContext sc) {
        System.abortJob(sc.getTriggerId());
        if (pendingCount() == 0) return;              // nothing waiting → stop watching
        System.enqueueJob(new SignedQuoteSyncJob());
        scheduleNext();
    }

    public static Integer pendingCount() {
        return [SELECT COUNT() FROM Quote WHERE Slack_Quote_Message_Ts__c != null
                AND Signed_Quote_Received__c = null AND LastModifiedDate = LAST_N_DAYS:3];
    }

    public static void ensureScheduled() {
        String pattern = JOB_PREFIX + '%';
        Integer active = [SELECT COUNT() FROM CronTrigger WHERE CronJobDetail.Name LIKE :pattern
                          AND State IN ('WAITING', 'ACQUIRED', 'EXECUTING')];
        if (active == 0) scheduleNext();
    }

    private static void scheduleNext() {
        Datetime n = System.now().addMinutes(1);
        String cron = n.second() + ' ' + n.minute() + ' ' + n.hour() + ' ' + n.day() + ' ' + n.month() + ' ? ' + n.year();
        System.schedule(JOB_PREFIX + ' ' + n.getTime(), cron, new SignedQuoteWatcher());
    }
}