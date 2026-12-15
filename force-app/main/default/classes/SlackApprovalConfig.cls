/**
 * Settings for the Slack Quote approval buttons.
 * The approver is the Slack member ID (U...) stored in Custom Label GM_Approver_Slack_Id.
 */
public without sharing class SlackApprovalConfig {
    public class ConfigException extends Exception {}

    // ---- edit here if your statuses change ----
    public static final String REQUEST_STATUS = 'In Review';
    public static final String APPROVE_STATUS = 'Approved';
    public static final String REJECT_STATUS  = 'Rejected';

    public static final String ACTION_APPROVE = 'Approve';
    public static final String ACTION_REJECT  = 'Reject';

    public static final String RESPONSE_URL_PREFIX = 'https://hooks.slack.com/';

    public static String  approverSlackId = System.Label.GM_Approver_Slack_Id;   // the one approver (Custom Label)
    public static Boolean askRejectReason = true;                               // Reject opens a "reason" pop-up

    @TestVisible private static String testSecret;

    public static String signingSecret() {
        if (testSecret != null) return testSecret;
        Slack_Approval_Setting__mdt cfg = Slack_Approval_Setting__mdt.getInstance('Default');
        if (cfg == null || String.isBlank(cfg.Signing_Secret__c)) {
            throw new ConfigException('Custom Metadata "Slack Approval Setting: Default" has no Signing Secret.');
        }
        return cfg.Signing_Secret__c.trim();
    }

    public static Boolean hasSigningSecret() {
        try {
            return String.isNotBlank(signingSecret());
        } catch (ConfigException e) {
            return false;
        }
    }

    /** True only for the Slack user in the Custom Label. Compared on Slack member ID, no email lookup. */
    public static Boolean isApprover(String slackUserId) {
        return String.isNotBlank(slackUserId)
            && String.isNotBlank(approverSlackId)
            && approverSlackId.trim().equals(slackUserId.trim());
    }

    /** Member IDs start with U (or W on Enterprise Grid). A D... value is a DM channel, not a person. */
    public static Boolean approverIdLooksValid() {
        return String.isNotBlank(approverSlackId) && Pattern.matches('[UW][A-Z0-9]{6,}', approverSlackId.trim());
    }

    public static Boolean isSlackResponseUrl(String url) {
        return url != null && url.startsWith(RESPONSE_URL_PREFIX);
    }
}