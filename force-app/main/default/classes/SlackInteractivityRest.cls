/**
 * Slack Interactivity endpoint (runs as the Site guest user).
 *
 * Request URL: https://<site domain>/<site path>/services/apexrest/slack/interactivity
 *
 * Design: the guest makes NO bot-token calls on the Approve path. It verifies the Slack signature,
 * checks the clicker's Slack member ID against Custom Label GM_Approver_Slack_Id, replies
 * "Received" on the message's response_url, and publishes Slack_Approval__e. The event trigger
 * updates the Quote and replaces the Slack message with the result (or the exact error).
 *
 * GET on the same URL returns a health check, so you can confirm in a browser which org the URL hits.
 */
@RestResource(urlMapping='/slack/interactivity')
global without sharing class SlackInteractivityRest {

    public static final String ACTION_APPROVE_ID = 'quote_approve';
    public static final String ACTION_REJECT_ID  = 'quote_reject';
    public static final String REASON_CALLBACK   = 'quote_reject_reason';

    @HttpGet
    global static void health() {
        RestResponse res = RestContext.response;
        res.statusCode = 200;
        res.addHeader('Content-Type', 'application/json');
        res.responseBody = Blob.valueOf(JSON.serialize(new Map<String, Object>{
            'ok' => true,
            'orgId' => UserInfo.getOrganizationId(),
            'signingSecretConfigured' => SlackApprovalConfig.hasSigningSecret(),
            'approverIdLooksValid' => SlackApprovalConfig.approverIdLooksValid()
        }));
    }

    @HttpPost
    global static void handle() {
        RestRequest req = RestContext.request;
        RestResponse res = RestContext.response;
        res.statusCode = 200;
        String responseUrl;
        try {
            String body = rawBody(req);
            if (!SlackSignature.isValid(SlackApprovalConfig.signingSecret(),
                    header(req, 'X-Slack-Request-Timestamp'), body, header(req, 'X-Slack-Signature'))) {
                res.statusCode = 401;                       // Slack shows a warning icon next to the button
                res.responseBody = Blob.valueOf('invalid signature');
                return;
            }
            Map<String, Object> p = (Map<String, Object>) JSON.deserializeUntyped(payloadJson(req, body));
            responseUrl = str(p, 'response_url');
            String type = str(p, 'type');
            if (type == 'block_actions') {
                onButton(p);
            } else if (type == 'view_submission') {
                onModalSubmit(p);
            }
        } catch (Exception e) {
            System.debug(LoggingLevel.ERROR, 'SlackInteractivityRest: ' + e.getMessage() + '\n' + e.getStackTraceString());
            // Make the failure visible: tell the clicker, or return 500 so Slack shows a warning icon.
            if (!tell(responseUrl, ':warning: Salesforce could not process your click: ' + e.getMessage())) {
                res.statusCode = 500;
            }
        }
    }

    // ---------------------------------------------------------------- button click

    private static void onButton(Map<String, Object> p) {
        List<Object> actions = (List<Object>) p.get('actions');
        if (actions == null || actions.isEmpty()) return;
        Map<String, Object> a = (Map<String, Object>) actions[0];
        String actionId = str(a, 'action_id');
        if (actionId != ACTION_APPROVE_ID && actionId != ACTION_REJECT_ID) return;

        String userId = str(obj(p, 'user'), 'id');
        String responseUrl = str(p, 'response_url');
        Id quoteId = quoteIdFrom(str(a, 'value'));            // value = "<quoteId>|<approver id>"

        if (quoteId == null) {
            tell(responseUrl, ':warning: This button has no valid Quote Id.');
            return;
        }
        if (!SlackApprovalConfig.isApprover(userId)) {
            tell(responseUrl, ':no_entry: You are not allowed to approve this quote.');
            return;
        }

        if (actionId == ACTION_APPROVE_ID) {
            acceptAndPublish(quoteId, SlackApprovalConfig.ACTION_APPROVE, userId, responseUrl, null);
        } else if (SlackApprovalConfig.askRejectReason == true) {
            openReasonModal(str(p, 'trigger_id'), quoteId, responseUrl);
        } else {
            acceptAndPublish(quoteId, SlackApprovalConfig.ACTION_REJECT, userId, responseUrl, null);
        }
    }

    // ---------------------------------------------------------------- reject reason pop-up

    private static void onModalSubmit(Map<String, Object> p) {
        Map<String, Object> view = obj(p, 'view');
        if (str(view, 'callback_id') != REASON_CALLBACK) return;

        Map<String, Object> meta = (Map<String, Object>) JSON.deserializeUntyped(str(view, 'private_metadata'));
        String responseUrl = str(meta, 'responseUrl');
        String userId = str(obj(p, 'user'), 'id');
        Id quoteId = quoteIdFrom(str(meta, 'quoteId'));

        if (quoteId == null || !SlackApprovalConfig.isApprover(userId)) {
            tell(responseUrl, ':no_entry: You are not allowed to reject this quote.');
            return;                                             // empty 200 closes the pop-up
        }
        Map<String, Object> values = obj(obj(view, 'state'), 'values');
        String reason = str(obj(obj(values, 'reason_block'), 'reason'), 'value');
        if (reason != null && reason.length() > 32000) reason = reason.left(32000);

        acceptAndPublish(quoteId, SlackApprovalConfig.ACTION_REJECT, userId, responseUrl, reason);
    }

    /** The only Slack API call the guest makes (needs the guest permission set with Slack_API_EC access). */
    private static void openReasonModal(String triggerId, Id quoteId, String responseUrl) {
        Map<String, Object> view = new Map<String, Object>{
            'type' => 'modal',
            'callback_id' => REASON_CALLBACK,
            'private_metadata' => JSON.serialize(new Map<String, Object>{
                'quoteId' => String.valueOf(quoteId), 'responseUrl' => responseUrl }),
            'title' => pt('Reject quote'),
            'submit' => pt('Reject'),
            'close' => pt('Cancel'),
            'blocks' => new List<Object>{
                new Map<String, Object>{
                    'type' => 'input',
                    'block_id' => 'reason_block',
                    'label' => pt('Reason for rejection'),
                    'element' => new Map<String, Object>{
                        'type' => 'plain_text_input', 'action_id' => 'reason', 'multiline' => true }
                }
            }
        };
        String error;
        try {
            Map<String, Object> r = SlackApi.post('views.open',
                new Map<String, Object>{ 'trigger_id' => triggerId, 'view' => view });
            if (r.get('ok') != true) error = String.valueOf(r.get('error'));
        } catch (Exception e) {
            error = e.getMessage();
        }
        if (error != null) {
            System.debug(LoggingLevel.ERROR, 'views.open failed: ' + error);
            tell(responseUrl, ':warning: Could not open the rejection form (' + error + '). Nothing was changed.');
        }
    }

    // ---------------------------------------------------------------- publish

    private static void acceptAndPublish(Id quoteId, String action, String slackUserId, String responseUrl, String reason) {
        // Callout first (before the publish), so it can never hit "uncommitted work pending".
        tell(responseUrl, ':hourglass_flowing_sand: Received. Updating the quote in Salesforce…');

        Database.SaveResult sr = EventBus.publish(new Slack_Approval__e(
            Quote_Id__c = quoteId,
            Action__c = action,
            Slack_User_Id__c = slackUserId,
            Response_Url__c = responseUrl,
            Reason__c = reason));
        if (!sr.isSuccess()) {
            String msg = sr.getErrors().isEmpty() ? 'unknown error' : sr.getErrors()[0].getMessage();
            System.debug(LoggingLevel.ERROR, 'Slack_Approval__e publish failed: ' + msg);
            tell(responseUrl, ':warning: Salesforce could not queue the update: ' + msg);
        }
    }

    // ---------------------------------------------------------------- helpers

    /** Ephemeral message to the clicker only. Never throws. */
    private static Boolean tell(String responseUrl, String text) {
        return SlackApprovalUpdateJob.sendNow(responseUrl, SlackApprovalUpdateJob.ephemeral(text));
    }

    private static Id quoteIdFrom(String value) {
        if (String.isBlank(value)) return null;
        try {
            Id i = Id.valueOf(value.substringBefore('|').trim());
            return i.getSObjectType() == Quote.SObjectType ? i : null;
        } catch (Exception e) {
            return null;
        }
    }

    // Apex REST can leave requestBody empty for form posts, so rebuild Slack's exact body if needed.
    private static String rawBody(RestRequest req) {
        String b = req.requestBody == null ? '' : req.requestBody.toString();
        if (String.isBlank(b) && req.params != null && req.params.containsKey('payload')) {
            b = 'payload=' + EncodingUtil.urlEncode(req.params.get('payload'), 'UTF-8').replace('*', '%2A');
        }
        return b;
    }

    private static String payloadJson(RestRequest req, String body) {
        if (req.params != null && req.params.containsKey('payload')) return req.params.get('payload');
        return EncodingUtil.urlDecode(body.substringAfter('payload='), 'UTF-8');
    }

    private static String header(RestRequest req, String name) {
        if (req.headers == null) return null;
        for (String k : req.headers.keySet()) {
            if (k.equalsIgnoreCase(name)) return req.headers.get(k);
        }
        return null;
    }

    private static Map<String, Object> pt(String text) {
        return new Map<String, Object>{ 'type' => 'plain_text', 'text' => text };
    }

    private static Map<String, Object> obj(Map<String, Object> m, String key) {
        return (m == null || !(m.get(key) instanceof Map<String, Object>)) ? null : (Map<String, Object>) m.get(key);
    }

    private static String str(Map<String, Object> m, String key) {
        return (m == null || m.get(key) == null) ? null : String.valueOf(m.get(key));
    }
}