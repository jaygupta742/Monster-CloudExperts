import { LightningElement } from 'lwc';
import getRedirectUrl from '@salesforce/apex/ReportsUserRedirectController.getRedirectUrl';

// Salesforce rejects with Errors, plain strings or objects ({ body: { message } } for Apex errors).
function describeError(e) {
    if (!e) {
        return 'Unable to open reports.';
    }
    if (typeof e === 'string') {
        return e;
    }
    if (e.body && e.body.message) {
        return e.body.message;
    }
    if (e.message) {
        return e.message;
    }
    try {
        return JSON.stringify(e);
    } catch (ignore) {
        return 'Unable to open reports.';
    }
}

export default class ReportsUserRedirectButton extends LightningElement {
    isBusy = false;
    errorMessage;
    blockedUrl; // set only when the browser blocks the automatic new tab

    async handleClick() {
        this.errorMessage = undefined;
        this.blockedUrl = undefined;
        this.isBusy = true;
        // Everything is inside try/catch: an async click handler that throws becomes an
        // unhandled promise rejection that the user can't see and we can't diagnose.
        try {
            const result = await getRedirectUrl();
            if (!result || !result.success) {
                throw new Error((result && result.message) || 'Unable to open reports.');
            }
            // Lightning Locker's SecureWindow.open accepts only http:, https:, mailto: and relative
            // URLs, so a blank tab can't be pre-opened with about:blank. Open the real URL once
            // Apex has returned it.
            const tab = window.open(result.url, '_blank');
            if (!tab) {
                // Some browsers block a tab opened after an async call: offer an ordinary link.
                this.blockedUrl = result.url;
            }
        } catch (e) {
            this.errorMessage = describeError(e);
        } finally {
            this.isBusy = false;
        }
    }
}
