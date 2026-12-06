import 'dart:convert';
import 'dart:math';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;

// === உங்கள் Supabase விவரங்களை இங்கே நிரப்பவும் ===
const String kBackendBaseUrl = 'https://bwowvsrcehixusbkhctv.supabase.co';
const String kBackendPublicKey = 'sb_publishable_ohZfbMRrAR2GwR-GtytDhA_WZ0ZknTK';
const String kDefaultCustomerId = 'MXC-300001';
const double kFallbackGoldRatePerGram = 7850.0;

const Color kRoyalBlue = Color(0xFF1D3587);
const Color kDeepBlue = Color(0xFF0E236B);
const Color kBrandRed = Color(0xFFD32F2F);
const Color kSoftBg = Color(0xFFF5F6FA);
const Color kVipGold = Color(0xFFD4AF37);
const Color kSuccessGreen = Color(0xFF2E7D32);

String buildVirtualAccountNumber(String phone, String customerId) {
  final digitsOnly = phone.replaceAll(RegExp(r'\D'), '');
  if (digitsOnly.length >= 6) {
    return 'MXVA01${digitsOnly.substring(digitsOnly.length - 6)}';
  }
  final idDigits = customerId.replaceAll(RegExp(r'\D'), '').padLeft(6, '0');
  return 'MXVA01$idDigits';
}

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const MixcomCustomerApp());
}

class MixcomCustomerApp extends StatelessWidget {
  const MixcomCustomerApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'MiXCOM Pay',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        colorScheme: ColorScheme.fromSeed(seedColor: kRoyalBlue),
        scaffoldBackgroundColor: kSoftBg,
      ),
      home: const CustomerEntryGate(),
    );
  }
}

class VirtualBankAccount {
  final String customerId;
  final String fullName;
  final String phone;
  final String accountNumber;
  final String ifsc;
  final String upiId;
  final String providerTag;
  final String status;

  const VirtualBankAccount({
    required this.customerId,
    required this.fullName,
    required this.phone,
    required this.accountNumber,
    required this.ifsc,
    required this.upiId,
    this.providerTag = 'EKO-CONNECTED',
    this.status = 'ACTIVE',
  });
}

class CustomerTxn {
  final String refId;
  final String category;
  final String title;
  final double amount;
  final String txnType; // CREDIT or DEBIT
  final String status;

  const CustomerTxn({
    required this.refId,
    required this.category,
    required this.title,
    required this.amount,
    required this.txnType,
    this.status = 'SUCCESS',
  });
}

class CustomerBackend {
  static Map<String, String> get _headers => {
        'apikey': kBackendPublicKey,
        'Authorization': 'Bearer $kBackendPublicKey',
        'Content-Type': 'application/json',
      };

  // Edge Function Gateway caller (/functions/v1/<routeSlug>)
  static Future<(bool, Map<String, dynamic>)> invokeGateway(
    String routeSlug,
    Map<String, dynamic> payload,
  ) async {
    try {
      final res = await http.post(
        Uri.parse('$kBackendBaseUrl/functions/v1/$routeSlug'),
        headers: _headers,
        body: jsonEncode(payload),
      );
      Map<String, dynamic> decoded = {};
      if (res.body.isNotEmpty) {
        try {
          final parsed = jsonDecode(res.body);
          if (parsed is Map<String, dynamic>) decoded = parsed;
        } catch (_) {}
      }
      final ok = res.statusCode >= 200 &&
          res.statusCode < 300 &&
          (decoded['success'] == null || decoded['success'] == true);
      return (ok, decoded);
    } catch (e) {
      return (false, {'message': e.toString()});
    }
  }

  static Future<double?> fetchGoldRatePerGram() async {
    try {
      final (ok, json) = await invokeGateway('oropocket-gold', {
        'action': 'get_gold_rate',
      });
      if (!ok) return null;
      final d1 = json['data'];
      if (d1 is Map<String, dynamic>) {
        final d2 = d1['data'];
        final prices = d2 is Map<String, dynamic> ? d2['prices'] : d1['prices'];
        if (prices is Map<String, dynamic> && prices['gold'] is Map<String, dynamic>) {
          final gold = prices['gold'] as Map<String, dynamic>;
          final rate = double.tryParse(
            (gold['final_buy_price'] ?? gold['buy'] ?? kFallbackGoldRatePerGram).toString(),
          );
          if (rate != null && rate > 0) return rate;
        }
      }
    } catch (_) {}
    return null;
  }

  static Future<VirtualBankAccount> ensureVirtualAccount({
    required String customerId,
    required String fullName,
    required String phone,
  }) async {
    final vaNo = buildVirtualAccountNumber(phone, customerId);
    const ifsc = 'ICIC0000104';
    final cleanHandle = customerId.toLowerCase().replaceAll('-', '');
    final upi = '$cleanHandle@mixcompay';

    try {
      await invokeGateway('eko-service', {
        'action': 'ensure_virtual_account',
        'customer_id': customerId,
        'method': 'POST',
        'payload': {
          'phone': phone,
          'virtual_account_no': vaNo,
          'ifsc_code': ifsc,
          'virtual_upi_id': upi,
        },
      });
    } catch (_) {}

    try {
      await http.post(
        Uri.parse('$kBackendBaseUrl/rest/v1/customer_virtual_accounts?on_conflict=customer_id'),
        headers: {
          ..._headers,
          'Prefer': 'resolution=ignore-duplicates,return=minimal',
        },
        body: jsonEncode({
          'customer_id': customerId,
          'full_name': fullName,
          'phone': phone,
          'virtual_account_no': vaNo,
          'ifsc_code': ifsc,
          'virtual_upi_id': upi,
          'provider_tag': 'EKO-CONNECTED',
          'status': 'ACTIVE',
        }),
      );

      final res = await http.get(
        Uri.parse('$kBackendBaseUrl/rest/v1/customer_virtual_accounts?customer_id=eq.$customerId&select=*'),
        headers: _headers,
      );

      if (res.statusCode >= 200 && res.statusCode < 300) {
        final List data = jsonDecode(res.body);
        if (data.isNotEmpty) {
          final row = data.first as Map<String, dynamic>;
          return VirtualBankAccount(
            customerId: (row['customer_id'] ?? customerId).toString(),
            fullName: (row['full_name'] ?? fullName).toString(),
            phone: (row['phone'] ?? phone).toString(),
            accountNumber: (row['virtual_account_no'] ?? vaNo).toString(),
            ifsc: (row['ifsc_code'] ?? ifsc).toString(),
            upiId: (row['virtual_upi_id'] ?? upi).toString(),
            providerTag: (row['provider_tag'] ?? 'EKO-CONNECTED').toString(),
            status: (row['status'] ?? 'ACTIVE').toString(),
          );
        }
      }
    } catch (_) {}

    return VirtualBankAccount(
      customerId: customerId,
      fullName: fullName,
      phone: phone,
      accountNumber: vaNo,
      ifsc: ifsc,
      upiId: upi,
    );
  }

  static Future<(double, double)> fetchWalletAndGold(String customerId) async {
    double balance = 0.0;
    double grams = 0.0;

    try {
      final wRes = await http.get(
        Uri.parse('$kBackendBaseUrl/rest/v1/wallets?user_id=eq.$customerId&select=balance'),
        headers: _headers,
      );
      if (wRes.statusCode >= 200 && wRes.statusCode < 300) {
        final List wData = jsonDecode(wRes.body);
        if (wData.isNotEmpty) {
          balance = double.tryParse((wData.first['balance'] ?? 0).toString()) ?? 0.0;
        }
      }

      final gRes = await http.get(
        Uri.parse('$kBackendBaseUrl/rest/v1/customer_gold_holdings?customer_id=eq.$customerId&select=gold_grams'),
        headers: _headers,
      );
      if (gRes.statusCode >= 200 && gRes.statusCode < 300) {
        final List gData = jsonDecode(gRes.body);
        if (gData.isNotEmpty) {
          grams = double.tryParse((gData.first['gold_grams'] ?? 0).toString()) ?? 0.0;
        }
      }
    } catch (_) {}

    return (balance, grams);
  }

  static Future<void> syncWalletAndGold({
    required String customerId,
    required double newBalance,
    required double newGoldGrams,
    required CustomerTxn txn,
  }) async {
    try {
      await http.post(
        Uri.parse('$kBackendBaseUrl/rest/v1/wallets?on_conflict=user_id'),
        headers: {
          ..._headers,
          'Prefer': 'resolution=merge-duplicates,return=minimal',
        },
        body: jsonEncode({
          'user_id': customerId,
          'balance': newBalance,
        }),
      );

      await http.post(
        Uri.parse('$kBackendBaseUrl/rest/v1/customer_gold_holdings?on_conflict=customer_id'),
        headers: {
          ..._headers,
          'Prefer': 'resolution=merge-duplicates,return=minimal',
        },
        body: jsonEncode({
          'customer_id': customerId,
          'gold_grams': newGoldGrams,
        }),
      );

      await http.post(
        Uri.parse('$kBackendBaseUrl/rest/v1/customer_txns'),
        headers: {
          ..._headers,
          'Prefer': 'return=minimal',
        },
        body: jsonEncode({
          'txn_ref': txn.refId,
          'customer_id': customerId,
          'category': txn.category,
          'title': txn.title,
          'amount': txn.amount,
          'txn_type': txn.txnType,
          'status': txn.status,
        }),
      );
    } catch (_) {}
  }

  static Future<List<CustomerTxn>> fetchTxns(String customerId) async {
    try {
      final res = await http.get(
        Uri.parse('$kBackendBaseUrl/rest/v1/customer_txns?customer_id=eq.$customerId&order=created_at.desc&limit=30'),
        headers: _headers,
      );
      if (res.statusCode >= 200 && res.statusCode < 300) {
        final List list = jsonDecode(res.body);
        return list.map((item) {
          final row = item as Map<String, dynamic>;
          return CustomerTxn(
            refId: (row['txn_ref'] ?? 'TXN').toString(),
            category: (row['category'] ?? 'BANK').toString(),
            title: (row['title'] ?? 'Transaction').toString(),
            amount: double.tryParse((row['amount'] ?? 0).toString()) ?? 0.0,
            txnType: (row['txn_type'] ?? 'CREDIT').toString(),
            status: (row['status'] ?? 'SUCCESS').toString(),
          );
        }).toList();
      }
    } catch (_) {}
    return [];
  }
}

class CustomerEntryGate extends StatefulWidget {
  const CustomerEntryGate({super.key});

  @override
  State<CustomerEntryGate> createState() => _CustomerEntryGateState();
}

class _CustomerEntryGateState extends State<CustomerEntryGate> {
  final _idCtrl = TextEditingController(text: kDefaultCustomerId);
  final _nameCtrl = TextEditingController();
  final _phoneCtrl = TextEditingController();
  final _mpinCtrl = TextEditingController();
  final _confirmMpinCtrl = TextEditingController();

  String? _savedMpin;
  bool _isLoggedIn = false;
  bool _isUnlocked = false;

  String _customerId = kDefaultCustomerId;
  String _fullName = 'MiXCOM Customer';
  String _phone = '';

  @override
  void dispose() {
    _idCtrl.dispose();
    _nameCtrl.dispose();
    _phoneCtrl.dispose();
    _mpinCtrl.dispose();
    _confirmMpinCtrl.dispose();
    super.dispose();
  }

  void _showSnack(String msg) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  void _handleLogin() {
    final phone = _phoneCtrl.text.trim();
    if (phone.length != 10) {
      _showSnack('Enter 10-digit mobile number');
      return;
    }
    final cid = _idCtrl.text.trim().isEmpty ? kDefaultCustomerId : _idCtrl.text.trim().toUpperCase();
    final name = _nameCtrl.text.trim().isEmpty ? 'Customer ($cid)' : _nameCtrl.text.trim();

    setState(() {
      _customerId = cid;
      _fullName = name;
      _phone = phone;
      _isLoggedIn = true;
      _isUnlocked = false;
      _mpinCtrl.clear();
      _confirmMpinCtrl.clear();
    });
  }

  void _handleMpinSubmit() {
    final pin = _mpinCtrl.text.trim();
    if (pin.length != 6) {
      _showSnack('Enter 6-digit MPIN');
      return;
    }
    if (_savedMpin == null) {
      if (pin != _confirmMpinCtrl.text.trim()) {
        _showSnack('MPIN does not match');
        return;
      }
      setState(() {
        _savedMpin = pin;
        _isUnlocked = true;
      });
    } else {
      if (pin == _savedMpin) {
        setState(() => _isUnlocked = true);
      } else {
        _showSnack('Invalid MPIN');
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_isLoggedIn && _isUnlocked) {
      return CustomerMainShell(
        customerId: _customerId,
        fullName: _fullName,
        phone: _phone,
        onLock: () {
          _mpinCtrl.clear();
          setState(() => _isUnlocked = false);
        },
        onLogout: () {
          _mpinCtrl.clear();
          _confirmMpinCtrl.clear();
          setState(() {
            _isUnlocked = false;
            _isLoggedIn = false;
          });
        },
      );
    }

    return Scaffold(
      body: Container(
        width: double.infinity,
        height: double.infinity,
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [kDeepBlue, kRoyalBlue],
          ),
        ),
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(20),
            child: Column(
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  decoration: BoxDecoration(
                    color: kVipGold,
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: const Text(
                    'MIXCOM CONNECTED BANKING',
                    style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800, color: Colors.black),
                  ),
                ),
                const SizedBox(height: 10),
                const Text(
                  'MiXCOM Pay',
                  style: TextStyle(fontSize: 28, fontWeight: FontWeight.bold, color: Colors.white),
                ),
                const SizedBox(height: 4),
                Text(
                  'Virtual Bank Account, 24K Gold & Instant Payments',
                  style: TextStyle(fontSize: 12, color: Colors.white.withOpacity(0.85)),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 20),
                Card(
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
                  color: Colors.white,
                  child: Padding(
                    padding: const EdgeInsets.all(20),
                    child: !_isLoggedIn
                        ? Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              TextField(
                                controller: _idCtrl,
                                decoration: const InputDecoration(
                                  labelText: 'Customer ID (e.g. MXC-300001)',
                                  border: OutlineInputBorder(),
                                ),
                              ),
                              const SizedBox(height: 12),
                              TextField(
                                controller: _nameCtrl,
                                decoration: const InputDecoration(
                                  labelText: 'Your Full Name',
                                  border: OutlineInputBorder(),
                                ),
                              ),
                              const SizedBox(height: 12),
                              TextField(
                                controller: _phoneCtrl,
                                keyboardType: TextInputType.phone,
                                maxLength: 10,
                                decoration: const InputDecoration(
                                  labelText: 'Mobile Number (10 digits)',
                                  border: OutlineInputBorder(),
                                ),
                              ),
                              const SizedBox(height: 14),
                              SizedBox(
                                width: double.infinity,
                                height: 48,
                                child: ElevatedButton(
                                  onPressed: _handleLogin,
                                  style: ElevatedButton.styleFrom(
                                    backgroundColor: kBrandRed,
                                    foregroundColor: Colors.white,
                                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                                  ),
                                  child: const Text(
                                    'Activate Virtual Account',
                                    style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                                  ),
                                ),
                              ),
                            ],
                          )
                        : Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                _savedMpin == null ? 'Set 6-Digit MPIN' : 'Enter 6-Digit MPIN',
                                style: const TextStyle(
                                  fontSize: 17,
                                  fontWeight: FontWeight.bold,
                                  color: kRoyalBlue,
                                ),
                              ),
                              const SizedBox(height: 12),
                              TextField(
                                controller: _mpinCtrl,
                                obscureText: true,
                                keyboardType: TextInputType.number,
                                maxLength: 6,
                                decoration: const InputDecoration(
                                  labelText: '6-Digit MPIN',
                                  border: OutlineInputBorder(),
                                ),
                              ),
                              if (_savedMpin == null) ...[
                                const SizedBox(height: 10),
                                TextField(
                                  controller: _confirmMpinCtrl,
                                  obscureText: true,
                                  keyboardType: TextInputType.number,
                                  maxLength: 6,
                                  decoration: const InputDecoration(
                                    labelText: 'Confirm 6-Digit MPIN',
                                    border: OutlineInputBorder(),
                                  ),
                                ),
                              ],
                              const SizedBox(height: 14),
                              SizedBox(
                                width: double.infinity,
                                height: 48,
                                child: ElevatedButton(
                                  onPressed: _handleMpinSubmit,
                                  style: ElevatedButton.styleFrom(
                                    backgroundColor: kBrandRed,
                                    foregroundColor: Colors.white,
                                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                                  ),
                                  child: Text(
                                    _savedMpin == null ? 'Save MPIN' : 'Unlock',
                                    style: const TextStyle(fontWeight: FontWeight.bold),
                                  ),
                                ),
                              ),
                            ],
                          ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class CustomerMainShell extends StatefulWidget {
  final String customerId;
  final String fullName;
  final String phone;
  final VoidCallback onLock;
  final VoidCallback onLogout;

  const CustomerMainShell({
    super.key,
    required this.customerId,
    required this.fullName,
    required this.phone,
    required this.onLock,
    required this.onLogout,
  });

  @override
  State<CustomerMainShell> createState() => _CustomerMainShellState();
}

class _CustomerMainShellState extends State<CustomerMainShell> {
  int _tabIndex = 0;
  double _walletBalance = 0.0;
  double _goldGrams = 0.0;
  double _goldRatePerGram = kFallbackGoldRatePerGram;
  late VirtualBankAccount _va;
  List<CustomerTxn> _txns = [];

  @override
  void initState() {
    super.initState();
    _va = VirtualBankAccount(
      customerId: widget.customerId,
      fullName: widget.fullName,
      phone: widget.phone,
      accountNumber: buildVirtualAccountNumber(widget.phone, widget.customerId),
      ifsc: 'ICIC0000104',
      upiId: '${widget.customerId.toLowerCase().replaceAll('-', '')}@mixcompay',
    );
    _refreshData(showToast: false);
  }

  void _showSnack(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  Future<void> _refreshData({bool showToast = true}) async {
    final va = await CustomerBackend.ensureVirtualAccount(
      customerId: widget.customerId,
      fullName: widget.fullName,
      phone: widget.phone,
    );
    final (bal, grams) = await CustomerBackend.fetchWalletAndGold(widget.customerId);
    final txns = await CustomerBackend.fetchTxns(widget.customerId);
    final liveRate = await CustomerBackend.fetchGoldRatePerGram();

    if (!mounted) return;
    setState(() {
      _va = va;
      _walletBalance = bal;
      _goldGrams = grams;
      _txns = txns;
      if (liveRate != null && liveRate > 0) _goldRatePerGram = liveRate;
    });

    if (showToast) {
      _showSnack('Synced with cloud & API gateway');
    }
  }

  Future<bool> _applyTransaction({
    required String category,
    required String title,
    required double amount,
    required String txnType,
    required double deltaBalance,
    double deltaGoldGrams = 0.0,
    String status = 'SUCCESS',
  }) async {
    final nextBal = _walletBalance + deltaBalance;
    final nextGold = _goldGrams + deltaGoldGrams;

    if (nextBal < 0 || nextGold < 0) {
      _showSnack('Insufficient balance');
      return false;
    }

    final randPart = 100000 + Random().nextInt(899999);
    final txn = CustomerTxn(
      refId: 'MXT-$randPart',
      category: category,
      title: title,
      amount: amount,
      txnType: txnType,
      status: status,
    );

    setState(() {
      _walletBalance = nextBal;
      _goldGrams = nextGold;
      _txns = [txn, ..._txns];
    });

    await CustomerBackend.syncWalletAndGold(
      customerId: widget.customerId,
      newBalance: nextBal,
      newGoldGrams: nextGold,
      txn: txn,
    );
    return true;
  }

  void _copyValue(String label, String val) {
    Clipboard.setData(ClipboardData(text: val));
    _showSnack('$label copied');
  }

  // GPay-style Transaction Receipt Detail Sheet
  void _showTxnReceiptSheet(CustomerTxn t) {
    final isCredit = t.txnType.toUpperCase() == 'CREDIT';
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) {
        return Container(
          decoration: const BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
          ),
          padding: const EdgeInsets.fromLTRB(20, 14, 20, 28),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 42,
                height: 4,
                decoration: BoxDecoration(
                  color: Colors.grey.shade300,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              const SizedBox(height: 18),
              CircleAvatar(
                radius: 28,
                backgroundColor: isCredit
                    ? kSuccessGreen.withOpacity(0.12)
                    : kBrandRed.withOpacity(0.12),
                child: Icon(
                  isCredit ? Icons.south_west : Icons.north_east,
                  color: isCredit ? kSuccessGreen : kBrandRed,
                  size: 28,
                ),
              ),
              const SizedBox(height: 12),
              Text(
                t.title,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.bold,
                  color: kRoyalBlue,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                '${isCredit ? '+' : '-'} ₹${t.amount.toStringAsFixed(2)}',
                style: TextStyle(
                  fontSize: 30,
                  fontWeight: FontWeight.w900,
                  color: isCredit ? kSuccessGreen : kBrandRed,
                ),
              ),
              const SizedBox(height: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                decoration: BoxDecoration(
                  color: const Color(0xFFE8F5E9),
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.check_circle, size: 15, color: kSuccessGreen),
                    const SizedBox(width: 5),
                    Text(
                      t.status,
                      style: const TextStyle(
                        color: kSuccessGreen,
                        fontWeight: FontWeight.w800,
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 18),
              const Divider(height: 1),
              const SizedBox(height: 14),
              _receiptRow('Reference ID', t.refId),
              _receiptRow('Service Category', t.category),
              _receiptRow('Transaction Type', t.txnType.toUpperCase()),
              _receiptRow('Customer ID', _va.customerId),
              _receiptRow('Virtual Account', _va.accountNumber),
              const SizedBox(height: 16),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: () => _copyValue('Transaction Ref ID', t.refId),
                      icon: const Icon(Icons.copy, size: 16),
                      label: const Text('Copy Ref ID'),
                      style: OutlinedButton.styleFrom(
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: ElevatedButton(
                      onPressed: () => Navigator.pop(ctx),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: kRoyalBlue,
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                      ),
                      child: const Text('Done', style: TextStyle(fontWeight: FontWeight.bold)),
                    ),
                  ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _receiptRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(label, style: const TextStyle(fontSize: 13, color: Colors.grey)),
          const SizedBox(width: 12),
          Flexible(
            child: Text(
              value,
              textAlign: TextAlign.right,
              style: const TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w700,
                color: Colors.black87,
              ),
            ),
          ),
        ],
      ),
    );
  }

  void _openSendMoneySheet({String initialMode = 'Bank / UPI'}) {
    final recipientCtrl = TextEditingController();
    final ifscOrHandleCtrl = TextEditingController(text: 'ICIC0000104');
    final amtCtrl = TextEditingController();
    String mode = initialMode;

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) => Padding(
          padding: EdgeInsets.fromLTRB(18, 18, 18, MediaQuery.of(ctx).viewInsets.bottom + 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('Send Money', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: kRoyalBlue)),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                children: ['Bank / UPI', 'Mobile / Contact', 'Virtual A/C'].map((m) {
                  return ChoiceChip(
                    label: Text(m, style: const TextStyle(fontSize: 11)),
                    selected: mode == m,
                    onSelected: (_) => setSheetState(() => mode = m),
                  );
                }).toList(),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: recipientCtrl,
                decoration: const InputDecoration(
                  labelText: 'Account No, UPI ID, or Mobile',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: ifscOrHandleCtrl,
                decoration: const InputDecoration(
                  labelText: 'IFSC / Remarks',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: amtCtrl,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(labelText: 'Amount (₹)', border: OutlineInputBorder()),
              ),
              const SizedBox(height: 14),
              SizedBox(
                width: double.infinity,
                height: 48,
                child: ElevatedButton(
                  onPressed: () async {
                    final target = recipientCtrl.text.trim();
                    final amt = double.tryParse(amtCtrl.text.trim()) ?? 0.0;
                    if (target.isEmpty || amt <= 0) {
                      _showSnack('Enter recipient and valid amount');
                      return;
                    }
                    Navigator.pop(ctx);
                    final (_, resJson) = await CustomerBackend.invokeGateway('eko-service', {
                      'action': 'connected_transfer',
                      'customer_id': widget.customerId,
                      'method': 'POST',
                      'payload': {
                        'mode': mode,
                        'target': target,
                        'ifsc_or_remarks': ifscOrHandleCtrl.text.trim(),
                        'amount': amt,
                        'virtual_account_no': _va.accountNumber,
                      },
                    });
                    final apiMsg = (resJson['message'] ?? '').toString().trim();
                    final ok = await _applyTransaction(
                      category: 'SEND_MONEY',
                      title: '$mode → $target',
                      amount: amt,
                      txnType: 'DEBIT',
                      deltaBalance: -amt,
                    );
                    if (ok) {
                      _showSnack(apiMsg.isNotEmpty ? apiMsg : 'Sent ₹${amt.toStringAsFixed(2)} to $target');
                    }
                  },
                  style: ElevatedButton.styleFrom(
                    backgroundColor: kRoyalBlue,
                    foregroundColor: Colors.white,
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                  ),
                  child: const Text('Transfer Now', style: TextStyle(fontWeight: FontWeight.bold)),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _openServiceSheet(String title, String hint, String actionName) {
    final numCtrl = TextEditingController();
    final amtCtrl = TextEditingController(text: '199');

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) => Padding(
        padding: EdgeInsets.fromLTRB(18, 18, 18, MediaQuery.of(ctx).viewInsets.bottom + 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: kRoyalBlue)),
            const SizedBox(height: 12),
            TextField(
              controller: numCtrl,
              decoration: InputDecoration(labelText: hint, border: const OutlineInputBorder()),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: amtCtrl,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(labelText: 'Amount (₹)', border: OutlineInputBorder()),
            ),
            const SizedBox(height: 14),
            SizedBox(
              width: double.infinity,
              height: 48,
              child: ElevatedButton(
                onPressed: () async {
                  final ref = numCtrl.text.trim();
                  final amt = double.tryParse(amtCtrl.text.trim()) ?? 0.0;
                  if (ref.isEmpty || amt <= 0) {
                    _showSnack('Enter details and valid amount');
                    return;
                  }
                  Navigator.pop(ctx);
                  final (_, resJson) = await CustomerBackend.invokeGateway('eko-service', {
                    'action': actionName,
                    'customer_id': widget.customerId,
                    'method': 'POST',
                    'payload': {
                      'service': title,
                      'consumer_ref': ref,
                      'amount': amt,
                      'virtual_account_no': _va.accountNumber,
                    },
                  });
                  final apiMsg = (resJson['message'] ?? '').toString().trim();
                  final ok = await _applyTransaction(
                    category: title.toUpperCase().replaceAll(' ', '_'),
                    title: '$title • $ref',
                    amount: amt,
                    txnType: 'DEBIT',
                    deltaBalance: -amt,
                  );
                  if (ok) {
                    _showSnack(apiMsg.isNotEmpty ? apiMsg : '$title completed');
                  }
                },
                style: ElevatedButton.styleFrom(
                  backgroundColor: kBrandRed,
                  foregroundColor: Colors.white,
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                ),
                child: const Text('Proceed to Pay', style: TextStyle(fontWeight: FontWeight.bold)),
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _openAddMoneySheet() {
    final amtCtrl = TextEditingController(text: '500');

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) => Padding(
        padding: EdgeInsets.fromLTRB(18, 18, 18, MediaQuery.of(ctx).viewInsets.bottom + 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Add Money via Virtual Account', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: kRoyalBlue)),
            const SizedBox(height: 6),
            Text('Virtual A/C: ${_va.accountNumber} • IFSC: ${_va.ifsc}', style: const TextStyle(fontSize: 12, color: Colors.grey)),
            const SizedBox(height: 12),
            TextField(
              controller: amtCtrl,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(labelText: 'Amount (₹)', border: OutlineInputBorder()),
            ),
            const SizedBox(height: 14),
            SizedBox(
              width: double.infinity,
              height: 48,
              child: ElevatedButton(
                onPressed: () async {
                  final amt = double.tryParse(amtCtrl.text.trim()) ?? 0.0;
                  if (amt <= 0) {
                    _showSnack('Enter valid amount');
                    return;
                  }
                  Navigator.pop(ctx);
                  final ok = await _applyTransaction(
                    category: 'VIRTUAL_VA',
                    title: 'Virtual A/C Top-up (${_va.accountNumber})',
                    amount: amt,
                    txnType: 'CREDIT',
                    deltaBalance: amt,
                  );
                  if (ok) _showSnack('₹${amt.toStringAsFixed(2)} credited');
                },
                style: ElevatedButton.styleFrom(
                  backgroundColor: kSuccessGreen,
                  foregroundColor: Colors.white,
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                ),
                child: const Text('Credit to Balance', style: TextStyle(fontWeight: FontWeight.bold)),
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _openQrSheet() {
    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) => Padding(
        padding: const EdgeInsets.all(22),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('My MiXCOM Pay QR', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: kRoyalBlue)),
            const SizedBox(height: 4),
            Text('${_va.fullName} • ${_va.customerId}', style: const TextStyle(fontSize: 12, color: Colors.grey)),
            const SizedBox(height: 16),
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: kSoftBg,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: kRoyalBlue.withOpacity(0.25)),
              ),
              child: Column(
                children: [
                  const Icon(Icons.qr_code_2, size: 132, color: kDeepBlue),
                  const SizedBox(height: 6),
                  Text(_va.upiId, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13)),
                  Text('A/C: ${_va.accountNumber}', style: const TextStyle(fontSize: 11, color: Colors.grey)),
                ],
              ),
            ),
            const SizedBox(height: 14),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    onPressed: () => _copyValue('UPI ID', _va.upiId),
                    child: const Text('Copy UPI'),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: ElevatedButton(
                    onPressed: () {
                      Navigator.pop(ctx);
                      _openSendMoneySheet(initialMode: 'Bank / UPI');
                    },
                    style: ElevatedButton.styleFrom(backgroundColor: kRoyalBlue, foregroundColor: Colors.white),
                    child: const Text('Scan & Pay'),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final pages = [
      _buildHomeTab(),
      _buildGoldTab(),
      _buildHistoryTab(),
      _buildProfileTab(),
    ];

    return Scaffold(
      body: SafeArea(child: pages[_tabIndex]),
      floatingActionButtonLocation: FloatingActionButtonLocation.centerDocked,
      floatingActionButton: FloatingActionButton(
        onPressed: _openQrSheet,
        backgroundColor: kRoyalBlue,
        foregroundColor: Colors.white,
        shape: const CircleBorder(),
        child: const Icon(Icons.qr_code_scanner),
      ),
      bottomNavigationBar: BottomAppBar(
        color: Colors.white,
        shape: const CircularNotchedRectangle(),
        notchMargin: 6,
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceAround,
          children: [
            _NavItem(
              icon: Icons.home_filled,
              label: 'Home',
              selected: _tabIndex == 0,
              onTap: () => setState(() => _tabIndex = 0),
            ),
            _NavItem(
              icon: Icons.savings_outlined,
              label: '24K Gold',
              selected: _tabIndex == 1,
              onTap: () => setState(() => _tabIndex = 1),
            ),
            const SizedBox(width: 40),
            _NavItem(
              icon: Icons.receipt_long_outlined,
              label: 'History',
              selected: _tabIndex == 2,
              onTap: () => setState(() => _tabIndex = 2),
            ),
            _NavItem(
              icon: Icons.person_outline,
              label: 'Profile',
              selected: _tabIndex == 3,
              onTap: () => setState(() => _tabIndex = 3),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildHomeTab() {
    return ListView(
      padding: const EdgeInsets.only(bottom: 84),
      children: [
        Container(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 20),
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [kDeepBlue, kRoyalBlue],
            ),
            borderRadius: BorderRadius.vertical(bottom: Radius.circular(24)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                        decoration: BoxDecoration(color: kVipGold, borderRadius: BorderRadius.circular(6)),
                        child: const Text('MX', style: TextStyle(fontWeight: FontWeight.w900, color: Colors.black, fontSize: 12)),
                      ),
                      const SizedBox(width: 8),
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text('MiXCOM Pay', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 17)),
                          Text('${_va.fullName} • ${_va.customerId}', style: TextStyle(color: Colors.white.withOpacity(0.8), fontSize: 11)),
                        ],
                      ),
                    ],
                  ),
                  Row(
                    children: [
                      IconButton(
                        onPressed: _openQrSheet,
                        icon: const Icon(Icons.qr_code_2, color: Colors.white),
                      ),
                      IconButton(
                        onPressed: () => _refreshData(showToast: true),
                        icon: const Icon(Icons.refresh, color: Colors.white),
                      ),
                    ],
                  ),
                ],
              ),
              const SizedBox(height: 16),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: Colors.white.withOpacity(0.12),
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: Colors.white.withOpacity(0.2)),
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('CONNECTED BALANCE', style: TextStyle(color: Colors.white.withOpacity(0.75), fontSize: 11)),
                        const SizedBox(height: 4),
                        Text('₹ ${_walletBalance.toStringAsFixed(2)}', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800, fontSize: 25)),
                        Text('Gold: ${_goldGrams.toStringAsFixed(4)} g', style: const TextStyle(color: kVipGold, fontWeight: FontWeight.bold, fontSize: 12)),
                      ],
                    ),
                    ElevatedButton.icon(
                      onPressed: _openAddMoneySheet,
                      style: ElevatedButton.styleFrom(
                        backgroundColor: kVipGold,
                        foregroundColor: Colors.black,
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                      ),
                      icon: const Icon(Icons.add, size: 18),
                      label: const Text('Add Money', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12)),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14),
          child: Card(
            color: Colors.white,
            elevation: 0,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
            child: Padding(
              padding: const EdgeInsets.all(15),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Text('Virtual Bank Account', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15, color: kRoyalBlue)),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                        decoration: BoxDecoration(color: const Color(0xFFE8F5E9), borderRadius: BorderRadius.circular(6)),
                        child: Text(_va.providerTag, style: const TextStyle(color: kSuccessGreen, fontWeight: FontWeight.bold, fontSize: 10)),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Text('A/C No: ${_va.accountNumber}', style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14)),
                  Text('IFSC: ${_va.ifsc}  •  UPI: ${_va.upiId}', style: const TextStyle(fontSize: 12, color: Colors.black87)),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton(
                          onPressed: () => _copyValue('Virtual A/C', _va.accountNumber),
                          child: const Text('Copy A/C', style: TextStyle(fontSize: 12)),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: OutlinedButton(
                          onPressed: () => _copyValue('Virtual UPI', _va.upiId),
                          child: const Text('Copy UPI', style: TextStyle(fontSize: 12)),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
        const SizedBox(height: 14),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14),
          child: Card(
            color: Colors.white,
            elevation: 0,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
            child: Padding(
              padding: const EdgeInsets.all(15),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('Payments & Services', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15, color: kRoyalBlue)),
                  const SizedBox(height: 14),
                  GridView.count(
                    crossAxisCount: 4,
                    shrinkWrap: true,
                    physics: const NeverScrollableScrollPhysics(),
                    mainAxisSpacing: 12,
                    crossAxisSpacing: 8,
                    childAspectRatio: 0.85,
                    children: [
                      _ServiceTile(
                        icon: Icons.send_to_mobile,
                        label: 'Send\nMoney',
                        color: kRoyalBlue,
                        onTap: () => _openSendMoneySheet(initialMode: 'Bank / UPI'),
                      ),
                      _ServiceTile(
                        icon: Icons.smartphone,
                        label: 'Phone\nRecharge',
                        color: kBrandRed,
                        onTap: () => _openServiceSheet('Phone Recharge', 'Mobile Number (10 digits)', 'mobile_prepaid'),
                      ),
                      _ServiceTile(
                        icon: Icons.bolt,
                        label: 'Electricity\nBBPS',
                        color: const Color(0xFFF57C00),
                        onTap: () => _openServiceSheet('Electricity Bill', 'Consumer / Biller Number', 'electricity'),
                      ),
                      _ServiceTile(
                        icon: Icons.credit_card,
                        label: 'Credit Card\nBill',
                        color: const Color(0xFF00796B),
                        onTap: () => _openServiceSheet('Credit Card Pay', 'Card / Reference Number', 'cc_bill'),
                      ),
                      _ServiceTile(
                        icon: Icons.account_balance_wallet,
                        label: 'Loan EMI\nPay',
                        color: const Color(0xFF5E35B1),
                        onTap: () => _openServiceSheet('Loan EMI Pay', 'Loan Account Number', 'loan_repay'),
                      ),
                      _ServiceTile(
                        icon: Icons.card_giftcard,
                        label: 'Gift\nVouchers',
                        color: const Color(0xFFC2185B),
                        onTap: () => _openServiceSheet('Gift Voucher', 'Voucher Code / Mobile', 'gift_voucher'),
                      ),
                      _ServiceTile(
                        icon: Icons.savings,
                        label: '24K Digital\nGold',
                        color: kVipGold,
                        onTap: () => setState(() => _tabIndex = 1),
                      ),
                      _ServiceTile(
                        icon: Icons.history,
                        label: 'Passbook /\nHistory',
                        color: kSuccessGreen,
                        onTap: () => setState(() => _tabIndex = 2),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildGoldTab() {
    final buyCtrl = TextEditingController(text: '200');
    final sellCtrl = TextEditingController(text: '0.01');

    return ListView(
      padding: const EdgeInsets.fromLTRB(14, 14, 14, 84),
      children: [
        Card(
          color: kRoyalBlue,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('24K DIGITAL GOLD VAULT', style: TextStyle(color: kVipGold, fontWeight: FontWeight.w800, fontSize: 12)),
                const SizedBox(height: 6),
                Text('${_goldGrams.toStringAsFixed(4)} g', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800, fontSize: 26)),
                Text(
                  'Live Rate: ₹${_goldRatePerGram.toStringAsFixed(2)}/g • Balance: ₹${_walletBalance.toStringAsFixed(2)}',
                  style: TextStyle(color: Colors.white.withOpacity(0.85), fontSize: 12),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),
        Card(
          color: Colors.white,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Buy 24K Gold', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15, color: kRoyalBlue)),
                const SizedBox(height: 10),
                TextField(
                  controller: buyCtrl,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(labelText: 'Amount in ₹', border: OutlineInputBorder()),
                ),
                const SizedBox(height: 10),
                SizedBox(
                  width: double.infinity,
                  height: 46,
                  child: ElevatedButton(
                    onPressed: () async {
                      final rupees = double.tryParse(buyCtrl.text.trim()) ?? 0.0;
                      if (rupees <= 0) {
                        _showSnack('Enter valid ₹ amount');
                        return;
                      }
                      final grams = rupees / _goldRatePerGram;
                      final (_, resJson) = await CustomerBackend.invokeGateway('oropocket-gold', {
                        'action': 'buy_gold',
                        'method': 'POST',
                        'payload': {
                          'amount': rupees,
                          'asset': 'gold',
                          'mobile': widget.phone.isNotEmpty ? widget.phone : widget.customerId,
                        },
                      });
                      final apiMsg = (resJson['message'] ?? '').toString().trim();
                      final ok = await _applyTransaction(
                        category: 'GOLD_BUY',
                        title: 'Buy 24K Gold (${grams.toStringAsFixed(4)}g)',
                        amount: rupees,
                        txnType: 'DEBIT',
                        deltaBalance: -rupees,
                        deltaGoldGrams: grams,
                      );
                      if (ok) {
                        _showSnack(apiMsg.isNotEmpty ? apiMsg : 'Bought ${grams.toStringAsFixed(4)}g 24K Gold');
                      }
                    },
                    style: ElevatedButton.styleFrom(backgroundColor: kBrandRed, foregroundColor: Colors.white),
                    child: const Text('Buy Gold', style: TextStyle(fontWeight: FontWeight.bold)),
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),
        Card(
          color: Colors.white,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Sell 24K Gold', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15, color: kRoyalBlue)),
                const SizedBox(height: 10),
                TextField(
                  controller: sellCtrl,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  decoration: const InputDecoration(labelText: 'Grams to Sell (e.g. 0.01)', border: OutlineInputBorder()),
                ),
                const SizedBox(height: 10),
                SizedBox(
                  width: double.infinity,
                  height: 46,
                  child: OutlinedButton(
                    onPressed: () async {
                      final grams = double.tryParse(sellCtrl.text.trim()) ?? 0.0;
                      if (grams <= 0) {
                        _showSnack('Enter valid grams');
                        return;
                      }
                      final rupees = grams * _goldRatePerGram;
                      final (_, resJson) = await CustomerBackend.invokeGateway('oropocket-gold', {
                        'action': 'sell_gold',
                        'method': 'POST',
                        'payload': {
                          'grams': grams,
                          'amount': rupees,
                          'asset': 'gold',
                          'mobile': widget.phone.isNotEmpty ? widget.phone : widget.customerId,
                        },
                      });
                      final apiMsg = (resJson['message'] ?? '').toString().trim();
                      final ok = await _applyTransaction(
                        category: 'GOLD_SELL',
                        title: 'Sell 24K Gold (${grams.toStringAsFixed(4)}g)',
                        amount: rupees,
                        txnType: 'CREDIT',
                        deltaBalance: rupees,
                        deltaGoldGrams: -grams,
                      );
                      if (ok) {
                        _showSnack(
                          apiMsg.isNotEmpty
                              ? apiMsg
                              : 'Sold ${grams.toStringAsFixed(4)}g gold for ₹${rupees.toStringAsFixed(2)}',
                        );
                      }
                    },
                    child: const Text('Sell Gold to Balance', style: TextStyle(fontWeight: FontWeight.bold, color: kRoyalBlue)),
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildHistoryTab() {
    if (_txns.isEmpty) {
      return const Center(child: Text('No transactions yet.', style: TextStyle(color: Colors.grey)));
    }
    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(14, 14, 14, 84),
      itemCount: _txns.length,
      separatorBuilder: (_, __) => const SizedBox(height: 10),
      itemBuilder: (_, idx) {
        final t = _txns[idx];
        final isCredit = t.txnType.toUpperCase() == 'CREDIT';
        return Card(
          color: Colors.white,
          elevation: 0,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
            side: BorderSide(color: Colors.grey.shade200),
          ),
          child: InkWell(
            borderRadius: BorderRadius.circular(14),
            onTap: () => _showTxnReceiptSheet(t),
            child: ListTile(
              contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
              leading: CircleAvatar(
                backgroundColor: isCredit
                    ? kSuccessGreen.withOpacity(0.12)
                    : kBrandRed.withOpacity(0.12),
                child: Icon(
                  isCredit ? Icons.south_west : Icons.north_east,
                  color: isCredit ? kSuccessGreen : kBrandRed,
                  size: 20,
                ),
              ),
              title: Text(t.title, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14)),
              subtitle: Text(
                '${t.category} • ${t.refId} • ${t.status}',
                style: const TextStyle(fontSize: 11, color: Colors.grey),
              ),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    '${isCredit ? '+' : '-'} ₹${t.amount.toStringAsFixed(2)}',
                    style: TextStyle(
                      color: isCredit ? kSuccessGreen : kBrandRed,
                      fontWeight: FontWeight.w800,
                      fontSize: 14,
                    ),
                  ),
                  const SizedBox(width: 4),
                  const Icon(Icons.chevron_right, size: 18, color: Colors.grey),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildProfileTab() {
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 20, 20, 84),
      children: [
        Center(
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 10),
            decoration: BoxDecoration(color: kRoyalBlue, borderRadius: BorderRadius.circular(10)),
            child: const Text(
              'MiXCOM Pay Customer',
              style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 18),
            ),
          ),
        ),
        const SizedBox(height: 14),
        Card(
          color: Colors.white,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Customer ID: ${_va.customerId}', style: const TextStyle(fontWeight: FontWeight.w800, color: kBrandRed)),
                const SizedBox(height: 6),
                Text('Name: ${_va.fullName}', style: const TextStyle(fontSize: 14)),
                Text('Phone: ${_va.phone}', style: const TextStyle(fontSize: 13, color: Colors.grey)),
                Text('Virtual A/C: ${_va.accountNumber}', style: const TextStyle(fontSize: 13, color: Colors.grey)),
                Text('Virtual UPI: ${_va.upiId}', style: const TextStyle(fontSize: 13, color: Colors.grey)),
              ],
            ),
          ),
        ),
        const SizedBox(height: 14),
        SizedBox(
          height: 48,
          child: ElevatedButton.icon(
            onPressed: widget.onLock,
            style: ElevatedButton.styleFrom(backgroundColor: kRoyalBlue, foregroundColor: Colors.white),
            icon: const Icon(Icons.lock_outline),
            label: const Text('Lock App'),
          ),
        ),
        const SizedBox(height: 10),
        SizedBox(
          height: 48,
          child: OutlinedButton.icon(
            onPressed: widget.onLogout,
            icon: const Icon(Icons.logout, color: kBrandRed),
            label: const Text('Sign Out', style: TextStyle(color: kBrandRed, fontWeight: FontWeight.bold)),
          ),
        ),
      ],
    );
  }
}

class _ServiceTile extends StatelessWidget {
  final IconData icon;
  final String label;
  final Color color;
  final VoidCallback onTap;

  const _ServiceTile({
    required this.icon,
    required this.label,
    required this.color,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(
              color: color.withOpacity(0.12),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Icon(icon, color: color, size: 22),
          ),
          const SizedBox(height: 6),
          Text(
            label,
            textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600, height: 1.15),
          ),
        ],
      ),
    );
  }
}

class _NavItem extends StatelessWidget {
  final IconData icon;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  const _NavItem({
    required this.icon,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final c = selected ? kRoyalBlue : Colors.grey;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(10),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, color: c, size: 22),
            Text(label, style: TextStyle(color: c, fontSize: 10, fontWeight: selected ? FontWeight.bold : FontWeight.normal)),
          ],
        ),
      ),
    );
  }
}
