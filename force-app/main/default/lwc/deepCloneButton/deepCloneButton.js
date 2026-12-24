import { LightningElement, api } from 'lwc';
import { NavigationMixin } from 'lightning/navigation';

// Developer name of the Coworker skill that plans the clone with the user.
const SKILL = 'deep_clone_record';

/**
 * The Deep Clone button on a record page. It has no screen and copies nothing: it opens Agentforce
 * Coworker with the deep clone skill and this record, and Coworker shows the plan. Everything after
 * that is the same conversation a user would have by typing the request.
 */
export default class DeepCloneButton extends NavigationMixin(LightningElement) {
    @api recordId;
    opening = false;

    @api invoke() {
        // A second click while the page changes would ask Coworker twice.
        if (this.opening || !this.recordId) {
            return;
        }
        this.opening = true;
        const question = `<skill>${SKILL}</skill> ${this.recordId}`;
        this[NavigationMixin.Navigate]({
            type: 'standard__webPage',
            attributes: {
                // c__term is the question; a new c__ts makes Coworker send it.
                url: `/lightning/coworker?c__term=${encodeURIComponent(question)}&c__ts=${Date.now()}`
            }
        });
        // eslint-disable-next-line @lwc/lwc/no-async-operation
        setTimeout(() => {
            this.opening = false;
        }, 3000);
    }
}
