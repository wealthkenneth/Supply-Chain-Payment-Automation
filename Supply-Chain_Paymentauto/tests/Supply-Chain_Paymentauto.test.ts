import { describe, it, expect, beforeEach } from 'vitest';
import { Clarinet, Tx, Chain, Account, types } from '@hirosystems/clarinet-js-sdk';

const CONTRACT_NAME = 'supply-chain-payment-auto';

describe('Supply Chain Payment Automation Tests', () => {
  let chain: Chain;
  let accounts: Map<string, Account>;
  let deployer: Account;
  let buyer: Account;
  let supplier: Account;
  let manufacturer: Account;
  let shipper: Account;

  beforeEach(() => {
    chain = new Chain();
    accounts = new Map();
    
    // Setup test accounts
    deployer = accounts.get('deployer')!;
    buyer = accounts.get('wallet_1')!;
    supplier = accounts.get('wallet_2')!;
    manufacturer = accounts.get('wallet_3')!;
    shipper = accounts.get('wallet_4')!;
  });

  describe('Order Creation', () => {
    it('should create a new order successfully', () => {
      const block = chain.mineBlock([
        Tx.contractCall(
          CONTRACT_NAME,
          'create-order',
          [
            types.principal(supplier.address),
            types.principal(manufacturer.address),
            types.principal(shipper.address),
            types.uint(1000), // total amount
            types.uint(300),  // manufacture payment
            types.uint(200),  // shipping payment
            types.uint(500),  // delivery payment
          ],
          buyer.address
        ),
      ]);

      expect(block.receipts).toHaveLength(1);
      expect(block.receipts[0].result).toContain('(ok u1)');
    });

    it('should fail when payment amounts do not sum to total', () => {
      const block = chain.mineBlock([
        Tx.contractCall(
          CONTRACT_NAME,
          'create-order',
          [
            types.principal(supplier.address),
            types.principal(manufacturer.address),
            types.principal(shipper.address),
            types.uint(1000), // total amount
            types.uint(300),  // manufacture payment
            types.uint(200),  // shipping payment
            types.uint(400),  // delivery payment (300+200+400 = 900 ≠ 1000)
          ],
          buyer.address
        ),
      ]);

      expect(block.receipts).toHaveLength(1);
      expect(block.receipts[0].result).toContain('(err u102)'); // ERR-INVALID-STATUS
    });
  });

  describe('Escrow Funding', () => {
    it('should fund escrow successfully', () => {
      // First create an order
      let block = chain.mineBlock([
        Tx.contractCall(
          CONTRACT_NAME,
          'create-order',
          [
            types.principal(supplier.address),
            types.principal(manufacturer.address),
            types.principal(shipper.address),
            types.uint(1000),
            types.uint(300),
            types.uint(200),
            types.uint(500),
          ],
          buyer.address
        ),
      ]);

      expect(block.receipts[0].result).toContain('(ok u1)');

      // Fund the escrow
      block = chain.mineBlock([
        Tx.contractCall(
          CONTRACT_NAME,
          'fund-escrow',
          [
            types.uint(1), // order-id
            types.uint(1000), // amount
          ],
          buyer.address
        ),
      ]);

      expect(block.receipts).toHaveLength(1);
      expect(block.receipts[0].result).toContain('(ok true)');
    });

    it('should fail when non-buyer tries to fund escrow', () => {
      // Create order first
      chain.mineBlock([
        Tx.contractCall(
          CONTRACT_NAME,
          'create-order',
          [
            types.principal(supplier.address),
            types.principal(manufacturer.address),
            types.principal(shipper.address),
            types.uint(1000),
            types.uint(300),
            types.uint(200),
            types.uint(500),
          ],
          buyer.address
        ),
      ]);

      // Try to fund with non-buyer account
      const block = chain.mineBlock([
        Tx.contractCall(
          CONTRACT_NAME,
          'fund-escrow',
          [
            types.uint(1),
            types.uint(1000),
          ],
          supplier.address // Not the buyer
        ),
      ]);

      expect(block.receipts[0].result).toContain('(err u100)'); // ERR-NOT-AUTHORIZED
    });
  });

  describe('Status Updates and Payments', () => {
    beforeEach(() => {
      // Setup: Create and fund an order
      chain.mineBlock([
        Tx.contractCall(
          CONTRACT_NAME,
          'create-order',
          [
            types.principal(supplier.address),
            types.principal(manufacturer.address),
            types.principal(shipper.address),
            types.uint(1000),
            types.uint(300),
            types.uint(200),
            types.uint(500),
          ],
          buyer.address
        ),
        Tx.contractCall(
          CONTRACT_NAME,
          'fund-escrow',
          [types.uint(1), types.uint(1000)],
          buyer.address
        ),
      ]);
    });

    it('should update status to manufactured by manufacturer', () => {
      const block = chain.mineBlock([
        Tx.contractCall(
          CONTRACT_NAME,
          'update-order-status',
          [
            types.uint(1), // order-id
            types.uint(1), // STATUS-MANUFACTURED
          ],
          manufacturer.address
        ),
      ]);

      expect(block.receipts[0].result).toContain('(ok true)');
    });

    it('should fail when unauthorized user tries to update status', () => {
      const block = chain.mineBlock([
        Tx.contractCall(
          CONTRACT_NAME,
          'update-order-status',
          [
            types.uint(1),
            types.uint(1), // STATUS-MANUFACTURED
          ],
          buyer.address // Buyer cannot update to manufactured
        ),
      ]);

      expect(block.receipts[0].result).toContain('(err u100)'); // ERR-NOT-AUTHORIZED
    });

    it('should prevent status regression', () => {
      // First update to manufactured
      chain.mineBlock([
        Tx.contractCall(
          CONTRACT_NAME,
          'update-order-status',
          [types.uint(1), types.uint(1)],
          manufacturer.address
        ),
      ]);

      // Try to go back to created status
      const block = chain.mineBlock([
        Tx.contractCall(
          CONTRACT_NAME,
          'update-order-status',
          [
            types.uint(1),
            types.uint(0), // STATUS-CREATED (regression)
          ],
          manufacturer.address
        ),
      ]);

      expect(block.receipts[0].result).toContain('(err u102)'); // ERR-INVALID-STATUS
    });
  });

  describe('Read-only Functions', () => {
    it('should get order details', () => {
      // Create an order first
      chain.mineBlock([
        Tx.contractCall(
          CONTRACT_NAME,
          'create-order',
          [
            types.principal(supplier.address),
            types.principal(manufacturer.address),
            types.principal(shipper.address),
            types.uint(1000),
            types.uint(300),
            types.uint(200),
            types.uint(500),
          ],
          buyer.address
        ),
      ]);

      // Get order details
      const orderDetails = chain.callReadOnlyFn(
        CONTRACT_NAME,
        'get-order',
        [types.uint(1)],
        deployer.address
      );

      expect(orderDetails.result).toContain('buyer');
      expect(orderDetails.result).toContain('supplier');
      expect(orderDetails.result).toContain('total-amount');
    });

    it('should get escrow balance', () => {
      // Create and fund order
      chain.mineBlock([
        Tx.contractCall(
          CONTRACT_NAME,
          'create-order',
          [
            types.principal(supplier.address),
            types.principal(manufacturer.address),
            types.principal(shipper.address),
            types.uint(1000),
            types.uint(300),
            types.uint(200),
            types.uint(500),
          ],
          buyer.address
        ),
        Tx.contractCall(
          CONTRACT_NAME,
          'fund-escrow',
          [types.uint(1), types.uint(500)],
          buyer.address
        ),
      ]);

      const balance = chain.callReadOnlyFn(
        CONTRACT_NAME,
        'get-escrow-balance',
        [types.uint(1)],
        deployer.address
      );

      expect(balance.result).toBe('u500');
    });

    it('should get current order counter', () => {
      // Create two orders
      chain.mineBlock([
        Tx.contractCall(
          CONTRACT_NAME,
          'create-order',
          [
            types.principal(supplier.address),
            types.principal(manufacturer.address),
            types.principal(shipper.address),
            types.uint(1000),
            types.uint(300),
            types.uint(200),
            types.uint(500),
          ],
          buyer.address
        ),
        Tx.contractCall(
          CONTRACT_NAME,
          'create-order',
          [
            types.principal(supplier.address),
            types.principal(manufacturer.address),
            types.principal(shipper.address),
            types.uint(2000),
            types.uint(600),
            types.uint(400),
            types.uint(1000),
          ],
          buyer.address
        ),
      ]);

      const counter = chain.callReadOnlyFn(
        CONTRACT_NAME,
        'get-order-counter',
        [],
        deployer.address
      );

      expect(counter.result).toBe('u2');
    });
  });
});