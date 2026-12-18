import '../schemes/guidance.dart';

import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../auth/auth.dart';
import 'app_preferences.dart';
import 'app_strings.dart';
import 'document_catalogue.dart';
import 'form_service.dart';
import 'state_document_registry.dart';

/// 5-Step Citizen Profile Setup Form matching Stitch Civic Trust & Discovery design
class CitizenProfileSetupPage extends StatefulWidget {
  final String? initialEmail;

  const CitizenProfileSetupPage({super.key, this.initialEmail});

  @override
  State<CitizenProfileSetupPage> createState() =>
      _CitizenProfileSetupPageState();
}

class _CitizenProfileSetupPageState extends State<CitizenProfileSetupPage> {
  int _currentStep = 1; // 1 to 5
  bool _isSubmitting = false;
  bool _isLoadingProfile = true;

  // Design Theme Colors
  static const Color primaryNavy = Color(0xFF0D2A4A);
  static const Color primaryNavyDark = Color(0xFF071B30);
  static const Color slateBorder = Color(0xFFCBD5E1);
  static const Color neutralBg = Color(0xFFF8FAFC);
  static const Color textMain = Color(0xFF0F172A);
  static const Color textMuted = Color(0xFF475569);
  static const Color textSoft = Color(0xFF64748B);
  static const Color accentBlue = Color(0xFF005DB7);

  // STEP 1 CONTROLLERS & STATE
  final TextEditingController _fullNameController = TextEditingController();
  final TextEditingController _dobController = TextEditingController();
  String _selectedGender = '';
  String _selectedMaritalStatus = '';

  // STEP 2 STATE
  String _selectedState = '';
  String _selectedDistrict = '';
  final TextEditingController _otherDistrictController =
      TextEditingController();
  final TextEditingController _tehsilController = TextEditingController();
  String _selectedAreaType = ''; // rural, urban, peri_urban
  String _selectedDomicileStatus = ''; // yes, in_progress, no
  bool? _localResidenceOutside;
  String _selectedTehsil = '';
  String _selectedOccupation = '';
  String _farmerLandStatus = '';
  String _employmentSector = '';
  String _businessStatus = '';
  String _selectedIncomeBracket = '';
  String _studyLevel = '';
  String _selectedCourse = '';
  String _institutionType = '';
  final TextEditingController _schoolCollegeController =
      TextEditingController();

  // STEP 4 STATE
  String _socialCategory = '';
  String _casteCertStatus = '';
  String _pwdStatus = '';
  final TextEditingController _disabilityPctController =
      TextEditingController();
  String _minorityStatus = '';
  String _incomeCertStatus = '';

  // STEP 5 STATE: Selected documents set
  final Set<String> _selectedDocuments = {};
  final ScrollController _formScrollController = ScrollController();
  final _income = TextEditingController();
  final _household = TextEditingController();
  List<String> _documents = [];
  bool _consent = false;
  bool _draftSaving = false;
  String? _draftMessage;
  bool _loadFailed = false;
  bool _docsFailed = false;
  bool _primarySubmissionSaved = false;
  bool _partialUpdateFailed = false;
  bool _serverHasPwdPct = false;
  int _docsRequestId = 0;
  Map<String, dynamic> _existingSchemeAnswers = {};

  static const List<String> _incomeBrackets = [
    'Up to ₹1,00,000',
    '₹1,00,001 - ₹1,50,000',
    '₹1,50,001 - ₹2,50,000',
    '₹2,50,001 - ₹5,00,000',
    '₹5,00,001 - ₹8,00,000',
    'Above ₹8,00,000',
    'Prefer Not to Say',
  ];

  static const Map<String, List<String>> _districtTehsilsMap = {
    'Lucknow': ['Lucknow Sadar', 'Malihabad', 'Mohanlalganj', 'Bakshi Ka Talab', 'Sarojini Nagar'],
    'Varanasi': ['Varanasi Sadar', 'Pindra', 'Raja Talab'],
    'Pune': ['Pune City', 'Haveli', 'Baramati', 'Junnar', 'Maval', 'Mulshi'],
    'Mumbai City': ['Fort', 'Byculla', 'Dadar', 'Parel'],
    'Bhopal': ['Huzur', 'Berasia', 'Kolar'],
    'Indore': ['Indore', 'Depalpur', 'Mhow (Dr. Ambedkar Nagar)', 'Sanwer'],
    'Jaipur': ['Jaipur', 'Amber', 'Bassi', 'Chomu', 'Sanganer'],
    'Patna': ['Patna Sadar', 'Danapur', 'Barh', 'Masaurhi'],
    'Ahmedabad': ['Ahmedabad City', 'Daskroi', 'Dholka', 'Sanand'],
    'Bengaluru Urban': ['Bengaluru North', 'Bengaluru South', 'Bengaluru East', 'Yelahanka', 'Anekal'],
    'Chennai': ['Egmore', 'Guindy', 'Mylapore', 'Perambur', 'Sholinganallur'],
  };

  List<String> get _currentTehsils => _districtTehsilsMap[_selectedDistrict] ?? const [];

  final List<String> _statesList = [
    'Andhra Pradesh',
    'Arunachal Pradesh',
    'Assam',
    'Bihar',
    'Chhattisgarh',
    'Goa',
    'Gujarat',
    'Haryana',
    'Himachal Pradesh',
    'Jharkhand',
    'Karnataka',
    'Kerala',
    'Madhya Pradesh',
    'Maharashtra',
    'Manipur',
    'Meghalaya',
    'Mizoram',
    'Nagaland',
    'Odisha',
    'Punjab',
    'Rajasthan',
    'Sikkim',
    'Tamil Nadu',
    'Telangana',
    'Tripura',
    'Uttar Pradesh',
    'Uttarakhand',
    'West Bengal',
    'Delhi (NCT)',
    'Jammu and Kashmir',
    'Ladakh',
    'Andaman and Nicobar Islands',
    'Chandigarh',
    'Dadra and Nagar Haveli and Daman and Diu',
    'Lakshadweep',
    'Puducherry',
  ];

  static const Map<String, List<String>> _stateDistrictsMap = {
    'Andhra Pradesh': [
      'Anantapur',
      'Chittoor',
      'East Godavari',
      'Guntur',
      'Krishna',
      'Kurnool',
      'Prakasam',
      'Srikakulam',
      'Sri Potti Sriramulu Nellore',
      'Visakhapatnam',
      'Vizianagaram',
      'West Godavari',
      'YSR Kadapa',
      'Other',
    ],
    'Arunachal Pradesh': [
      'Tawang',
      'West Kameng',
      'East Kameng',
      'Papum Pare',
      'Lower Subansiri',
      'Upper Subansiri',
      'West Siang',
      'East Siang',
      'Upper Siang',
      'Changlang',
      'Tirap',
      'Other',
    ],
    'Assam': [
      'Baksa',
      'Barpeta',
      'Biswanath',
      'Bongaigaon',
      'Cachar',
      'Charaideo',
      'Chirang',
      'Darrang',
      'Dhemaji',
      'Dhubri',
      'Dibrugarh',
      'Goalpara',
      'Golaghat',
      'Guwahati / Kamrup',
      'Jorhat',
      'Nagaon',
      'Silchar',
      'Sonitpur',
      'Tinsukia',
      'Other',
    ],
    'Bihar': [
      'Araria',
      'Arwal',
      'Aurangabad',
      'Banka',
      'Begusarai',
      'Bhagalpur',
      'Bhojpur',
      'Buxar',
      'Darbhanga',
      'East Champaran',
      'Gaya',
      'Gopalganj',
      'Jamui',
      'Jehanabad',
      'Katihar',
      'Khagaria',
      'Kishanganj',
      'Lakhisarai',
      'Madhepura',
      'Madhubani',
      'Munger',
      'Muzaffarpur',
      'Nalanda',
      'Nawada',
      'Patna',
      'Purnia',
      'Rohtas',
      'Saharsa',
      'Samastipur',
      'Saran',
      'Sheikhpura',
      'Sheohar',
      'Sitamarhi',
      'Siwan',
      'Supaul',
      'Vaishali',
      'West Champaran',
      'Other',
    ],
    'Chhattisgarh': [
      'Balod',
      'Baloda Bazar',
      'Balrampur',
      'Bastar',
      'Bemetara',
      'Bijapur',
      'Bilaspur',
      'Dantewada',
      'Dhamtari',
      'Durg',
      'Gariaband',
      'Janjgir-Champa',
      'Jashpur',
      'Kabirdham',
      'Kanker',
      'Kondagaon',
      'Korba',
      'Koriya',
      'Mahasamund',
      'Mungeli',
      'Narayanpur',
      'Raigarh',
      'Raipur',
      'Rajnandgaon',
      'Sukma',
      'Surajpur',
      'Surguja',
      'Other',
    ],
    'Goa': [
      'North Goa',
      'South Goa',
      'Panaji',
      'Margao',
      'Vasco da Gama',
      'Mapusa',
      'Ponda',
      'Other',
    ],
    'Gujarat': [
      'Ahmedabad',
      'Amreli',
      'Anand',
      'Aravalli',
      'Banaskantha',
      'Bharuch',
      'Bhavnagar',
      'Botad',
      'Chhota Udaipur',
      'Dahod',
      'Dang',
      'Devbhoomi Dwarka',
      'Gandhinagar',
      'Gir Somnath',
      'Jamnagar',
      'Junagadh',
      'Kheda',
      'Kutch',
      'Mahisagar',
      'Mehsana',
      'Morbi',
      'Narmada',
      'Navsari',
      'Panchmahal',
      'Patan',
      'Porbandar',
      'Rajkot',
      'Sabarkantha',
      'Surat',
      'Surendranagar',
      'Tapi',
      'Vadodara',
      'Valsad',
      'Other',
    ],
    'Haryana': [
      'Ambala',
      'Bhiwani',
      'Charkhi Dadri',
      'Faridabad',
      'Fatehabad',
      'Gurugram',
      'Hisar',
      'Jhajjar',
      'Jind',
      'Kaithal',
      'Karnal',
      'Kurukshetra',
      'Mahendragarh',
      'Nuh',
      'Palwal',
      'Panchkula',
      'Panipat',
      'Rewari',
      'Rohtak',
      'Sirsa',
      'Sonipat',
      'Yamunanagar',
      'Other',
    ],
    'Himachal Pradesh': [
      'Bilaspur',
      'Chamba',
      'Hamirpur',
      'Kangra',
      'Kinnaur',
      'Kullu',
      'Lahaul and Spiti',
      'Mandi',
      'Shimla',
      'Sirmaur',
      'Solan',
      'Una',
      'Other',
    ],
    'Jharkhand': [
      'Bokaro',
      'Chatra',
      'Deoghar',
      'Dhanbad',
      'Dumka',
      'East Singhbhum (Jamshedpur)',
      'Garhwa',
      'Giridih',
      'Godda',
      'Gumla',
      'Hazaribagh',
      'Jamtara',
      'Khunti',
      'Koderma',
      'Latehar',
      'Lohardaga',
      'Pakur',
      'Palamu',
      'Ramgarh',
      'Ranchi',
      'Sahibganj',
      'Seraikela Kharsawan',
      'Simdega',
      'West Singhbhum',
      'Other',
    ],
    'Karnataka': [
      'Bagalkot',
      'Ballari',
      'Belagavi',
      'Bengaluru Rural',
      'Bengaluru Urban',
      'Bidar',
      'Chamarajanagar',
      'Chikkaballapura',
      'Chikkamagaluru',
      'Chitradurga',
      'Dakshina Kannada (Mangaluru)',
      'Davanagere',
      'Dharwad (Hubballi)',
      'Gadag',
      'Hassan',
      'Haveri',
      'Kalaburagi',
      'Kodagu',
      'Kolar',
      'Koppal',
      'Mandya',
      'Mysuru',
      'Raichur',
      'Ramanagara',
      'Shivamogga',
      'Tumakuru',
      'Udupi',
      'Uttara Kannada',
      'Vijayapura',
      'Yadgir',
      'Other',
    ],
    'Kerala': [
      'Alappuzha',
      'Ernakulam (Kochi)',
      'Idukki',
      'Kannur',
      'Kasaragod',
      'Kollam',
      'Kottayam',
      'Kozhikode',
      'Malappuram',
      'Palakkad',
      'Pathanamthitta',
      'Thiruvananthapuram',
      'Thrissur',
      'Wayanad',
      'Other',
    ],
    'Madhya Pradesh': [
      'Agar Malwa',
      'Alirajpur',
      'Anuppur',
      'Ashoknagar',
      'Balaghat',
      'Barwani',
      'Betul',
      'Bhind',
      'Bhopal',
      'Burhanpur',
      'Chhatarpur',
      'Chhindwara',
      'Damoh',
      'Datia',
      'Dewas',
      'Dhar',
      'Dindori',
      'Guna',
      'Gwalior',
      'Harda',
      'Hoshangabad (Narmadapuram)',
      'Indore',
      'Jabalpur',
      'Jhabua',
      'Katni',
      'Khandwa',
      'Khargone',
      'Mandla',
      'Mandsaur',
      'Morena',
      'Narsinghpur',
      'Neemuch',
      'Panna',
      'Raisen',
      'Rajgarh',
      'Ratlam',
      'Rewa',
      'Sagar',
      'Satna',
      'Sehore',
      'Seoni',
      'Shahdol',
      'Shajapur',
      'Sheopur',
      'Shivpuri',
      'Sidhi',
      'Singrauli',
      'Tikamgarh',
      'Ujjain',
      'Umaria',
      'Vidisha',
      'Other',
    ],
    'Maharashtra': [
      'Ahmednagar',
      'Akola',
      'Amravati',
      'Aurangabad (Chhatrapati Sambhajinagar)',
      'Beed',
      'Bhandara',
      'Buldhana',
      'Chandrapur',
      'Dhule',
      'Gadchiroli',
      'Gondia',
      'Hingoli',
      'Jalgaon',
      'Jalna',
      'Kolhapur',
      'Latur',
      'Mumbai City',
      'Mumbai Suburban',
      'Nagpur',
      'Nanded',
      'Nandurbar',
      'Nashik',
      'Osmanabad (Dharashiv)',
      'Palghar',
      'Parbhani',
      'Pune',
      'Raigad',
      'Ratnagiri',
      'Sangli',
      'Satara',
      'Sindhudurg',
      'Solapur',
      'Thane',
      'Wardha',
      'Washim',
      'Yavatmal',
      'Other',
    ],
    'Manipur': [
      'Bishnupur',
      'Chandel',
      'Churachandpur',
      'Imphal East',
      'Imphal West',
      'Jiribam',
      'Kakching',
      'Kamjong',
      'Kangpokpi',
      'Noney',
      'Pherzawl',
      'Senapati',
      'Tamenglong',
      'Tengnoupal',
      'Thoubal',
      'Ukhrul',
      'Other',
    ],
    'Meghalaya': [
      'East Garo Hills',
      'East Jaintia Hills',
      'East Khasi Hills (Shillong)',
      'North Garo Hills',
      'Ri Bhoi',
      'South Garo Hills',
      'South West Garo Hills',
      'South West Khasi Hills',
      'West Garo Hills',
      'West Jaintia Hills',
      'West Khasi Hills',
      'Other',
    ],
    'Mizoram': [
      'Aizawl',
      'Champhai',
      'Hnahthial',
      'Khawzawl',
      'Kolasib',
      'Lawngtlai',
      'Lunglei',
      'Mamit',
      'Saiha',
      'Saitual',
      'Serchhip',
      'Other',
    ],
    'Nagaland': [
      'Chumoukedima',
      'Dimapur',
      'Kiphire',
      'Kohima',
      'Longleng',
      'Mokokchung',
      'Mon',
      'Niuland',
      'Noklak',
      'Peren',
      'Phek',
      'Shamator',
      'Tseminyu',
      'Tuensang',
      'Wokha',
      'Zunheboto',
      'Other',
    ],
    'Odisha': [
      'Angul',
      'Balangir',
      'Balasore',
      'Bargarh',
      'Bhadrak',
      'Boudh',
      'Cuttack',
      'Deogarh',
      'Dhenkanal',
      'Gajapati',
      'Ganjam',
      'Jagatsinghpur',
      'Jajpur',
      'Jharsuguda',
      'Kalahandi',
      'Kandhamal',
      'Kendrapara',
      'Kendujhar (Keonjhar)',
      'Khordha (Bhubaneswar)',
      'Koraput',
      'Malkangiri',
      'Mayurbhanj',
      'Nabarangpur',
      'Nayagarh',
      'Nuapada',
      'Puri',
      'Rayagada',
      'Sambalpur',
      'Subarnapur (Sonepur)',
      'Sundargarh',
      'Other',
    ],
    'Punjab': [
      'Amritsar',
      'Barnala',
      'Bathinda',
      'Faridkot',
      'Fatehgarh Sahib',
      'Fazilka',
      'Ferozepur',
      'Gurdaspur',
      'Hoshiarpur',
      'Jalandhar',
      'Kapurthala',
      'Ludhiana',
      'Malerkotla',
      'Mansa',
      'Moga',
      'Muktsar',
      'Pathankot',
      'Patiala',
      'Rupnagar',
      'Sahibzada Ajit Singh Nagar (Mohali)',
      'Sangrur',
      'Shahid Bhagat Singh Nagar (Nawanshahr)',
      'Tarn Taran',
      'Other',
    ],
    'Rajasthan': [
      'Ajmer',
      'Alwar',
      'Banswara',
      'Baran',
      'Barmer',
      'Bharatpur',
      'Bhilwara',
      'Bikaner',
      'Bundi',
      'Chittorgarh',
      'Churu',
      'Dausa',
      'Dholpur',
      'Dungarpur',
      'Hanumangarh',
      'Jaipur',
      'Jaisalmer',
      'Jalore',
      'Jhalawar',
      'Jhunjhunu',
      'Jodhpur',
      'Karauli',
      'Kota',
      'Nagaur',
      'Pali',
      'Pratapgarh',
      'Rajsamand',
      'Sawai Madhopur',
      'Sikar',
      'Sirohi',
      'Sri Ganganagar',
      'Tonk',
      'Udaipur',
      'Other',
    ],
    'Sikkim': [
      'Gangtok',
      'Mangan',
      'Namchi',
      'Gyalshing',
      'Pakyong',
      'Soreng',
      'Other',
    ],
    'Tamil Nadu': [
      'Ariyalur',
      'Chengalpattu',
      'Chennai',
      'Coimbatore',
      'Cuddalore',
      'Dharmapuri',
      'Dindigul',
      'Erode',
      'Kallakurichi',
      'Kanchipuram',
      'Kanyakumari',
      'Karur',
      'Krishnagiri',
      'Madurai',
      'Mayiladuthurai',
      'Nagapattinam',
      'Namakkal',
      'Nilgiris',
      'Perambalur',
      'Pudukkottai',
      'Ramanathapuram',
      'Ranipet',
      'Salem',
      'Sivaganga',
      'Tenkasi',
      'Thanjavur',
      'Theni',
      'Thoothukudi',
      'Tiruchirappalli',
      'Tirunelveli',
      'Tirupathur',
      'Tiruppur',
      'Tiruvallur',
      'Tiruvannamalai',
      'Tiruvarur',
      'Vellore',
      'Viluppuram',
      'Virudhunagar',
      'Other',
    ],
    'Telangana': [
      'Adilabad',
      'Bhadradri Kothagudem',
      'Hyderabad',
      'Jagtial',
      'Jangaon',
      'Jayashankar Bhupalpally',
      'Jogulamba Gadwal',
      'Kamareddy',
      'Karimnagar',
      'Khammam',
      'Komaram Bheem Asifabad',
      'Mahabubabad',
      'Mahbubnagar',
      'Mancherial',
      'Medak',
      'Medchal-Malkajgiri',
      'Mulugu',
      'Nagarkurnool',
      'Nalgonda',
      'Narayanpet',
      'Nirmal',
      'Nizamabad',
      'Peddapalli',
      'Rajanna Sircilla',
      'Rangareddy',
      'Sangareddy',
      'Siddipet',
      'Suryapet',
      'Vikarabad',
      'Wanaparthy',
      'Warangal',
      'Hanamkonda',
      'Yadadri Bhuvanagiri',
      'Other',
    ],
    'Tripura': [
      'Dhalai',
      'Gomati',
      'Khowai',
      'North Tripura',
      'Sepahijala',
      'South Tripura',
      'Unakoti',
      'West Tripura (Agartala)',
      'Other',
    ],
    'Uttar Pradesh': [
      'Agra',
      'Aligarh',
      'Ambedkar Nagar',
      'Amethi',
      'Amroha',
      'Auraiya',
      'Ayodhya (Faizabad)',
      'Azamgarh',
      'Baghpat',
      'Bahraich',
      'Ballia',
      'Balrampur',
      'Banda',
      'Barabanki',
      'Bareilly',
      'Basti',
      'Bhadohi',
      'Bijnor',
      'Budaun',
      'Bulandshahr',
      'Chandauli',
      'Chitrakoot',
      'Deoria',
      'Etah',
      'Etawah',
      'Farrukhabad',
      'Fatehpur',
      'Firozabad',
      'Gautam Buddha Nagar (Noida)',
      'Ghaziabad',
      'Ghazipur',
      'Gonda',
      'Gorakhpur',
      'Hamirpur',
      'Hapur',
      'Hardoi',
      'Hathras',
      'Jalaun',
      'Jaunpur',
      'Jhansi',
      'Kannauj',
      'Kanpur Dehat',
      'Kanpur Nagar',
      'Kasganj',
      'Kaushambi',
      'Kushinagar',
      'Lakhimpur Kheri',
      'Lalitpur',
      'Lucknow',
      'Maharajganj',
      'Mahoba',
      'Mainpuri',
      'Mathura',
      'Mau',
      'Meerut',
      'Mirzapur',
      'Moradabad',
      'Muzaffarnagar',
      'Pilibhit',
      'Pratapgarh',
      'Prayagraj (Allahabad)',
      'Raebareli',
      'Rampur',
      'Saharanpur',
      'Sambhal',
      'Sant Kabir Nagar',
      'Shahjahanpur',
      'Shamli',
      'Shravasti',
      'Siddharthnagar',
      'Sitapur',
      'Sonbhadra',
      'Sultanpur',
      'Unnao',
      'Varanasi',
      'Other',
    ],
    'Uttarakhand': [
      'Almora',
      'Bageshwar',
      'Chamoli',
      'Champawat',
      'Dehradun',
      'Haridwar',
      'Nainital',
      'Pauri Garhwal',
      'Pithoragarh',
      'Rudraprayag',
      'Tehri Garhwal',
      'Udham Singh Nagar',
      'Uttarkashi',
      'Other',
    ],
    'West Bengal': [
      'Alipurduar',
      'Bankura',
      'Birbhum',
      'Cooch Behar',
      'Dakshin Dinajpur',
      'Darjeeling',
      'Hooghly',
      'Howrah',
      'Jalpaiguri',
      'Jhargram',
      'Kalimpong',
      'Kolkata',
      'Malda',
      'Murshidabad',
      'Nadia',
      'North 24 Parganas',
      'Paschim Bardhaman',
      'Paschim Medinipur',
      'Purba Bardhaman',
      'Purba Medinipur',
      'Purulia',
      'South 24 Parganas',
      'Uttar Dinajpur',
      'Other',
    ],
    'Delhi (NCT)': [
      'Central Delhi',
      'East Delhi',
      'New Delhi',
      'North Delhi',
      'North East Delhi',
      'North West Delhi',
      'Shahdara',
      'South Delhi',
      'South East Delhi',
      'South West Delhi',
      'West Delhi',
      'Other',
    ],
    'Jammu and Kashmir': [
      'Anantnag',
      'Bandipora',
      'Baramulla',
      'Budgam',
      'Doda',
      'Ganderbal',
      'Jammu',
      'Kathua',
      'Kishtwar',
      'Kulgam',
      'Kupwara',
      'Poonch',
      'Pulwama',
      'Rajouri',
      'Ramban',
      'Reasi',
      'Samba',
      'Shopian',
      'Srinagar',
      'Udhampur',
      'Other',
    ],
    'Ladakh': ['Leh', 'Kargil', 'Other'],
  };

  List<String> get _currentDistricts {
    return _stateDistrictsMap[_selectedState] ?? ['Other'];
  }

  static const Map<String, List<String>> _levelToCoursesMap = {
    'School': [
      'Primary School (Class 1st to 5th)',
      'Upper Primary / Middle School (Class 6th to 8th)',
      'Class 9th (Secondary School)',
      'Class 10th (Matriculation)',
      'Class 11th - Science (PCM / PCB)',
      'Class 11th - Commerce',
      'Class 11th - Arts / Humanities',
      'Class 12th - Science (PCM / PCB)',
      'Class 12th - Commerce',
      'Class 12th - Arts / Humanities',
    ],
    'College / University': [
      'B.Tech / B.E (Engineering)',
      'B.Sc (Bachelor of Science)',
      'B.A (Bachelor of Arts)',
      'B.Com (Bachelor of Commerce)',
      'BBA / BMS (Management)',
      'BCA (Computer Applications)',
      'MBBS / BDS / AYUSH (Medical / Dental)',
      'B.Pharm (Pharmacy)',
      'LLB / Integrated Law',
      'B.Ed / D.El.Ed (Education)',
      'M.Tech / M.E',
      'M.Sc (Master of Science)',
      'M.A (Master of Arts)',
      'M.Com (Master of Commerce)',
      'MBA / PGDM (Management)',
      'MCA (Computer Applications)',
      'MD / MS / MDS (Medical Postgrad)',
      'Doctoral Scholar / PhD Research',
      'Other Degree Course',
    ],
    'ITI / Polytechnic': [
      'Polytechnic Diploma (Engineering & Tech)',
      'Polytechnic Diploma (Non-Engineering)',
      'ITI Trade - Electrician',
      'ITI Trade - Fitter / Turner / Machinist',
      'ITI Trade - Welder / Plumber',
      'ITI Trade - Computer Operator (COPA)',
      'ITI Trade - Diesel Mechanic / Motor Vehicle',
      'Vocational / Skill Development Certificate',
      'Other Technical Diploma',
    ],
  };

  List<String> get _currentCourses {
    return _levelToCoursesMap[_studyLevel] ??
        [
          'Class 10th (Matriculation)',
          'Class 12th (Higher Secondary)',
          'Undergraduate Degree',
          'Postgraduate Degree',
          'Other Course',
        ];
  }

  final List<String> _categoriesList = [
    'General (Unreserved)',
    'OBC (Other Backward Class)',
    'SC (Scheduled Caste)',
    'ST (Scheduled Tribe)',
    'EWS (Economically Weaker Section)',
    'Not Sure / General / Unspecified',
  ];

  @override
  void initState() {
    super.initState();
    _loadExistingProfile();
  }

  /// Loads the citizen's single persistent profile from backend MongoDB
  Future<void> _loadExistingProfile() async {
    final auth = ClerkAuthService.instance;

    try {
      final saved = await FormService.request('/profile');
      final Map<String, dynamic> profile = Map<String, dynamic>.from(saved);
      final rawDraft = saved['draft'];
      final bool hasDraft =
          rawDraft is Map<String, dynamic> && rawDraft.isNotEmpty;
      final bool isFullDraftSnapshot = hasDraft &&
          rawDraft.containsKey('pwd_status') &&
          rawDraft.containsKey('social_category') &&
          rawDraft.containsKey('caste_certificate_status') &&
          rawDraft.containsKey('minority_status') &&
          rawDraft.containsKey('income_certificate_status');
      const clearableDraftKeys = {
        'social_category',
        'caste_certificate_status',
        'pwd_status',
        'minority_status',
        'income_certificate_status',
        'tehsil',
        'study_level',
        'education_course',
        'institution_type',
        'school_or_college_name',
        'annual_income',
      };
      if (hasDraft) {
        for (final entry in rawDraft.entries) {
          final k = entry.key;
          final v = entry.value;
          if (k == 'documents') {
            // Preserve intentional Clear All (empty list) inside active draft
            if (v is List) {
              profile[k] = v;
            }
          } else if (k == 'local_residence_outside') {
            profile[k] = v;
          } else if (isFullDraftSnapshot &&
              clearableDraftKeys.contains(k) &&
              v is String &&
              v.trim().isEmpty) {
            profile[k] = '';
          } else if (v != null && (v is! String || v.trim().isNotEmpty)) {
            profile[k] = v;
          }
        }
      }
      final localDraftExtras = await FormService.loadDraftExtras();
      final bool useLocalExtras = localDraftExtras != null &&
          (hasDraft || localDraftExtras['pending_sync'] == true);

      if (mounted) {
        _serverHasPwdPct = saved['disability_percentage'] != null;
        final rawAns = saved['scheme_answers'];
        _existingSchemeAnswers = rawAns is Map
            ? Map<String, dynamic>.from(rawAns)
            : {};
        String pickExtra(String localKey, String answerKey) {
          if (useLocalExtras &&
              localDraftExtras.containsKey(localKey)) {
            return (localDraftExtras[localKey] ?? '').toString();
          }
          return (_existingSchemeAnswers[answerKey] ?? '').toString();
        }

        _farmerLandStatus =
            pickExtra('farmer_land_status', 'profile:farmer_land_status');
        _employmentSector =
            pickExtra('employment_sector', 'profile:employment_sector');
        _businessStatus =
            pickExtra('business_status', 'profile:business_status');
        var loadedBracket =
            pickExtra('income_bracket', 'profile:income_bracket');
        if (loadedBracket == 'Below ₹1,00,000') {
          loadedBracket = 'Up to ₹1,00,000';
        }
        _selectedIncomeBracket = loadedBracket;

        final rawIncome = profile['annual_income']?.toString().trim() ?? '';
        if (RegExp(r'^[0-9]+([.][0-9]+)?$').hasMatch(rawIncome)) {
          _income.text = rawIncome;
          // Exact numeric income and bracket remain mutually consistent
          _selectedIncomeBracket = '';
        } else if (rawIncome == 'Below ₹1,00,000') {
          _selectedIncomeBracket = 'Up to ₹1,00,000';
        } else if (_incomeBrackets.contains(rawIncome)) {
          _selectedIncomeBracket = rawIncome;
        } else if (rawIncome.isNotEmpty) {
          _income.text = rawIncome;
          _selectedIncomeBracket = '';
        }

        _household.text = profile['household_size']?.toString() ?? '';

        final bool draftSensitiveAny = [
          'social_category',
          'caste_certificate_status',
          'pwd_status',
          'minority_status',
          'income_certificate_status',
        ].any((key) => (profile[key] ?? '').toString().trim().isNotEmpty);
        final dynamic submittedConsentFlag =
            _existingSchemeAnswers['profile:sensitive_consent'];
        final dynamic localConsentFlag =
            useLocalExtras ? localDraftExtras['sensitive_consent'] : null;

        if (localConsentFlag is bool) {
          _consent = localConsentFlag;
        } else if (isFullDraftSnapshot && !draftSensitiveAny) {
          _consent = false;
        } else if (submittedConsentFlag is bool) {
          // Never allow previously retained server disability_percentage to
          // reactivate explicitly withdrawn consent across reloads.
          _consent = submittedConsentFlag;
        } else {
          _consent =
              draftSensitiveAny || (!hasDraft && _serverHasPwdPct);
        }

        if (!_consent) {
          _disabilityPctController.clear();
        } else if (useLocalExtras &&
            localDraftExtras.containsKey('disability_percentage')) {
          _disabilityPctController.text =
              (localDraftExtras['disability_percentage'] ?? '').toString();
        } else if (profile['disability_percentage'] != null) {
          _disabilityPctController.text =
              profile['disability_percentage'].toString();
        }
      }
      if (mounted) {
        setState(() {
          if (profile['full_name'] != null &&
              profile['full_name'].toString().trim().isNotEmpty) {
            _fullNameController.text = profile['full_name'].toString().trim();
          } else if (auth.userName.isNotEmpty && auth.userName != 'Citizen') {
            _fullNameController.text = auth.userName;
          }

          if (profile['dob'] != null &&
              profile['dob'].toString().trim().isNotEmpty) {
            _dobController.text = profile['dob'].toString().trim();
          }

          if (profile['gender'] != null) {
            _selectedGender = profile['gender'].toString();
          }

          if (profile['marital_status'] != null) {
            _selectedMaritalStatus = profile['marital_status'].toString();
          }

          if (profile['state'] != null &&
              _statesList.contains(profile['state'])) {
            _selectedState = profile['state'].toString();
          }

          if ((profile['district'] ?? '').toString().isNotEmpty) {
            final dist = profile['district'].toString();
            if (_currentDistricts.contains(dist)) {
              _selectedDistrict = dist;
            } else {
              _selectedDistrict = 'Other';
              _otherDistrictController.text = dist;
            }
          }

          if (profile['tehsil'] != null) {
            final t = profile['tehsil'].toString().trim();
            _tehsilController.text = t;
            if (_currentTehsils.contains(t)) {
              _selectedTehsil = t;
            } else if (t.isNotEmpty) {
              _selectedTehsil = 'Other';
            }
          }

          if (profile['area_type'] != null) {
            _selectedAreaType = profile['area_type'].toString();
          }

          if (profile['domicile_status'] != null) {
            _selectedDomicileStatus = profile['domicile_status'].toString();
          }

          if (profile['local_residence_outside'] is bool) {
            _localResidenceOutside = profile['local_residence_outside'] as bool;
          } else {
            _localResidenceOutside = null;
          }

          if (profile['occupation'] != null) {
            _selectedOccupation = profile['occupation'].toString();
          }

          if (profile['study_level'] != null) {
            _studyLevel = profile['study_level'].toString();
          }

          if (profile['education_course'] != null) {
            final c = profile['education_course'].toString();
            if (_currentCourses.contains(c)) {
              _selectedCourse = c;
            } else if (_currentCourses.isNotEmpty) {
              _selectedCourse = '';
            }
          }

          if (profile['institution_type'] != null) {
            _institutionType = profile['institution_type'].toString();
          }

          if (profile['school_or_college_name'] != null) {
            _schoolCollegeController.text = profile['school_or_college_name']
                .toString();
          }

          if (profile['social_category'] != null &&
              _categoriesList.contains(profile['social_category'])) {
            _socialCategory = profile['social_category'].toString();
          }

          if (profile['caste_certificate_status'] != null) {
            _casteCertStatus = profile['caste_certificate_status'].toString();
          }

          if (profile['pwd_status'] != null) {
            _pwdStatus = profile['pwd_status'].toString();
          }

          if (profile['minority_status'] != null) {
            _minorityStatus = profile['minority_status'].toString();
          }

          if (profile['income_certificate_status'] != null) {
            _incomeCertStatus = profile['income_certificate_status'].toString();
          }

          if (profile['documents'] is List) {
            _selectedDocuments
              ..clear()
              ..addAll(
                DocumentCatalog.normalizeList(
                  profile['documents'] as List,
                  stateName: _selectedState,
                ),
              );
          }
        });
      }
    } catch (_) {
      _loadFailed = true;
    }
    if (mounted) {
      setState(() => _isLoadingProfile = false);
    }
  }

  @override
  void dispose() {
    _fullNameController.dispose();
    _dobController.dispose();
    _otherDistrictController.dispose();
    _tehsilController.dispose();
    _income.dispose();
    _household.dispose();
    _schoolCollegeController.dispose();
    _disabilityPctController.dispose();
    _formScrollController.dispose();
    super.dispose();
  }

  Future<void> _selectDateOfBirth(BuildContext context) async {
    DateTime initialDate = DateTime(2000, 1, 1);
    final text = _dobController.text.trim();
    if (text.isNotEmpty) {
      try {
        final parts = text.replaceAll('-', '/').replaceAll(' ', '').split('/');
        if (parts.length == 3) {
          int d = int.parse(parts[0]);
          int m = int.parse(parts[1]);
          int y = int.parse(parts[2]);
          initialDate = parts[0].length == 4
              ? DateTime(d, m, y)
              : DateTime(y, m, d);
        }
      } catch (_) {}
    }

    final DateTime? picked = await showDatePicker(
      context: context,
      initialDate:
          initialDate.isAfter(DateTime.now()) || initialDate.year < 1920
          ? null
          : initialDate,
      firstDate: DateTime(1920),
      lastDate: DateTime.now(),
      helpText: 'SELECT YOUR DATE OF BIRTH',
      builder: (context, child) {
        return Theme(
          data: Theme.of(context).copyWith(
            colorScheme: const ColorScheme.light(
              primary: primaryNavy,
              onPrimary: Colors.white,
              onSurface: textMain,
            ),
            textButtonTheme: TextButtonThemeData(
              style: TextButton.styleFrom(foregroundColor: primaryNavy),
            ),
          ),
          child: child!,
        );
      },
    );

    if (picked != null) {
      final day = picked.day.toString().padLeft(2, '0');
      final month = picked.month.toString().padLeft(2, '0');
      final year = picked.year.toString();
      setState(() {
        _dobController.text = '$day / $month / $year';
      });
    }
  }

  void _nextStep() {
    if (_currentStep == 3 &&
        ((_household.text.isNotEmpty &&
                (int.tryParse(_household.text) ?? 0) < 1) ||
            (_income.text.isNotEmpty &&
                !RegExp(r'^[0-9]+([.][0-9]+)?$').hasMatch(_income.text)))) {
      _showError('Use numbers or leave these fields blank.');
      return;
    }
    if (_currentStep == 4 &&
        _consent &&
        _pwdStatus == 'Yes' &&
        _disabilityPctController.text.trim().isNotEmpty) {
      final pct = double.tryParse(_disabilityPctController.text.trim());
      if (pct == null || pct < 0 || pct > 100) {
        _showError('Disability percentage must be between 0 and 100.');
        return;
      }
    }
    if (_currentStep == 4) _loadDocuments();
    if (_currentStep < 5) {
      setState(() {
        _currentStep++;
        _draftMessage = null;
      });
      if (_formScrollController.hasClients) {
        _formScrollController.jumpTo(0);
      }
    } else {
      _submitForm();
    }
  }

  void _prevStep() {
    if (_currentStep > 1) {
      setState(() => _currentStep--);
      if (_formScrollController.hasClients) {
        _formScrollController.jumpTo(0);
      }
    } else {
      Navigator.of(context).maybePop();
    }
  }

  void _showError(String message) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message), backgroundColor: Colors.redAccent),
    );
  }

  String _effectiveIncomeValue() {
    final exact = _income.text.trim();
    if (exact.isNotEmpty) return exact;
    if (_selectedIncomeBracket.isNotEmpty &&
        _selectedIncomeBracket != 'Prefer Not to Say') {
      return _selectedIncomeBracket;
    }
    return '';
  }

  String _effectiveTehsilValue() {
    if (_currentTehsils.isNotEmpty) {
      if (_selectedTehsil == 'Other') return _tehsilController.text.trim();
      return _selectedTehsil;
    }
    return _tehsilController.text.trim();
  }

  int? _calculateAgeFromDob() {
    final text = _dobController.text.trim();
    if (text.isEmpty) return null;
    try {
      final parts = text.replaceAll('-', '/').replaceAll(' ', '').split('/');
      if (parts.length != 3) return null;
      final a = int.parse(parts[0]);
      final b = int.parse(parts[1]);
      final c = int.parse(parts[2]);
      final dob = parts[0].length == 4 ? DateTime(a, b, c) : DateTime(c, b, a);
      final now = DateTime.now();
      var age = now.year - dob.year;
      if (now.month < dob.month ||
          (now.month == dob.month && now.day < dob.day)) {
        age--;
      }
      if (age < 0 || age > 125) return null;
      return age;
    } catch (_) {
      return null;
    }
  }

  List<({String docName, String statusLabel, String reason, VoidCallback onKeepStatusUncheckDoc, VoidCallback onMarkAvailable})>
      _detectDeclarationConflicts() {
    final conflicts = DocumentCatalog.findDeclarationConflicts(
      declaredDocs: _selectedDocuments,
      incomeCertStatus: _incomeCertStatus,
      casteCertStatus: _casteCertStatus,
      domicileStatus: _selectedDomicileStatus,
      includeSensitiveStatuses: _consent,
      stateName: _selectedState,
    );
    return [
      for (final c in conflicts)
        (
          docName: c.docName,
          statusLabel: c.humanStatus,
          reason: c.reason,
          onKeepStatusUncheckDoc: () {
            setState(() {
              final next = DocumentCatalog.applyDocumentDelta(
                _selectedDocuments,
                c.docName,
                declared: false,
                stateName: _selectedState,
              );
              _selectedDocuments
                ..clear()
                ..addAll(next);
              _primarySubmissionSaved = false;
            });
          },
          onMarkAvailable: () {
            setState(() {
              switch (c.profileFieldKey) {
                case 'income_certificate_status':
                  _incomeCertStatus = c.availableStatusValue;
                case 'caste_certificate_status':
                  _casteCertStatus = c.availableStatusValue;
                case 'domicile_status':
                  _selectedDomicileStatus = c.availableStatusValue;
              }
              _primarySubmissionSaved = false;
            });
          },
        ),
    ];
  }

  Map<String, dynamic> _extraProfileUpdates() {
    final schemeUpdates = <String, dynamic>{
      'profile:sensitive_consent': _consent,
    };
    final effectiveBracket =
        _income.text.trim().isNotEmpty ? '' : _selectedIncomeBracket;
    final desired = {
      'profile:farmer_land_status':
          _selectedOccupation == 'Farmer' ? _farmerLandStatus : '',
      'profile:employment_sector':
          _selectedOccupation == 'Salaried Employee' ? _employmentSector : '',
      'profile:business_status': (_selectedOccupation == 'Business Owner' ||
              _selectedOccupation == 'Self-Employed')
          ? _businessStatus
          : '',
      'profile:income_bracket': effectiveBracket,
    };
    for (final entry in desired.entries) {
      if (entry.value.trim().isNotEmpty) {
        schemeUpdates[entry.key] = entry.value.trim();
      } else if (_existingSchemeAnswers.containsKey(entry.key)) {
        schemeUpdates[entry.key] = null;
      }
    }
    final pct = double.tryParse(_disabilityPctController.text.trim());
    return {
      'scheme_answers': schemeUpdates,
      if (_consent && _pwdStatus == 'Yes' && pct != null && pct >= 0 && pct <= 100)
        'disability_percentage': pct
      else
        'disability_percentage': null,
      if (!_consent) ...{
        'social_category': null,
        'caste_certificate_status': null,
        'pwd_status': null,
        'minority_status': null,
        'income_certificate_status': null,
      },
    };
  }

  CitizenFormData _formData() {
    final effectiveDistrict = _selectedDistrict == 'Other'
        ? (_otherDistrictController.text.trim().isNotEmpty
              ? _otherDistrictController.text.trim()
              : '')
        : _selectedDistrict;

    final auth = ClerkAuthService.instance;
    final effectiveEmail = widget.initialEmail ?? auth.userEmail;
    final clerkUid = auth.clerkUserId;

    return CitizenFormData(
      fullName: _fullNameController.text.trim(),
      dob: _dobController.text.trim(),
      gender: _selectedGender,
      maritalStatus: _selectedMaritalStatus,
      state: _selectedState,
      district: effectiveDistrict,
      tehsil: _effectiveTehsilValue(),
      areaType: _selectedAreaType,
      domicileStatus: _selectedDomicileStatus,
      localResidenceOutside: _localResidenceOutside,
      householdSize: int.tryParse(_household.text),
      language: AppPreferences.instance.currentLanguage,
      occupation: _selectedOccupation,
      studyLevel: _selectedOccupation == 'Student' ? _studyLevel : '',
      educationCourse: _selectedOccupation == 'Student' ? _selectedCourse : '',
      institutionType: _selectedOccupation == 'Student' ? _institutionType : '',
      schoolOrCollegeName: _selectedOccupation == 'Student'
          ? _schoolCollegeController.text.trim()
          : '',
      socialCategory: _consent ? _socialCategory : '',
      casteCertificateStatus: _consent &&
              _socialCategory != 'General (Unreserved)' &&
              _socialCategory != 'Not Sure / General / Unspecified'
          ? _casteCertStatus
          : '',
      pwdStatus: _consent ? _pwdStatus : '',
      minorityStatus: _consent ? _minorityStatus : '',
      incomeCertificateStatus: _consent ? _incomeCertStatus : '',
      annualIncome: _effectiveIncomeValue(),
      documents: DocumentCatalog.normalizeList(
        _selectedDocuments,
        stateName: _selectedState,
      ),
      email: effectiveEmail,
      clerkUserId: clerkUid,
    );
  }

  Future<void> _saveDraft() async {
    if (_draftSaving || _isSubmitting) return;
    setState(() {
      _draftSaving = true;
      _draftMessage = null;
    });
    // Persist ONLY inside `draft` and save account-scoped local draft extras
    // ONLY AFTER server confirms storage so failed saves never diverge versions.
    final payload = <String, dynamic>{
      'draft': _formData().toJson(),
    };
    final res = await FormService.instance.updateProfile(payload);
    if (res != null) {
      await FormService.saveDraftExtras({
        'sensitive_consent': _consent,
        'farmer_land_status':
            _selectedOccupation == 'Farmer' ? _farmerLandStatus : '',
        'employment_sector':
            _selectedOccupation == 'Salaried Employee' ? _employmentSector : '',
        'business_status': (_selectedOccupation == 'Business Owner' ||
                _selectedOccupation == 'Self-Employed')
            ? _businessStatus
            : '',
        'income_bracket':
            _income.text.trim().isNotEmpty ? '' : _selectedIncomeBracket,
        'disability_percentage':
            _consent ? _disabilityPctController.text.trim() : '',
      });
    }
    if (mounted) {
      setState(() {
        _draftSaving = false;
        _draftMessage = res == null
            ? 'Draft could not be saved'
            : AppStrings.tr('draft_saved_msg');
      });
    }
  }

  Future<void> _submitForm() async {
    if (_isSubmitting || _draftSaving) return;
    final conflicts = _detectDeclarationConflicts();
    if (conflicts.isNotEmpty) {
      _showError(
        'Please resolve the conflicting certificate status and document checkbox in Step 5 before saving.',
      );
      return;
    }
    setState(() {
      _isSubmitting = true;
      _partialUpdateFailed = false;
    });
    try {
      String message = 'Profile Saved Successfully!';
      if (!_primarySubmissionSaved) {
        final result = await FormService.instance.submitCitizenProfile(
          _formData(),
        );
        message = result['message']?.toString() ?? message;
        _primarySubmissionSaved = true;
      }
      final extras = _extraProfileUpdates();
      if (extras.isNotEmpty) {
        final extraResult = await FormService.instance.updateProfile(extras);
        if (extraResult == null) {
          if (!_consent) {
            await FormService.saveDraftExtras({
              'sensitive_consent': false,
              'disability_percentage': '',
              'pending_sync': true,
            });
          }
          if (mounted) {
            setState(() => _partialUpdateFailed = true);
            _showError(
              'Core profile saved, but additional preferences could not be saved. Tap Retry to finish without duplicating your submission.',
            );
          }
          return;
        }
      }
      await FormService.clearDraftExtras();
      await AppPreferences.instance.setStateName(
        _selectedState.isEmpty ? 'All States' : _selectedState,
      );
      if (!mounted) return;

      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('✓ $message Searching matching schemes...'),
          backgroundColor: primaryNavy,
          duration: const Duration(seconds: 2),
        ),
      );

      Navigator.of(context).pushNamedAndRemoveUntil(
        '/home',
        (_) => false,
        arguments: _fullNameController.text.trim().isNotEmpty
            ? _fullNameController.text.trim()
            : null,
      );
    } catch (e) {
      if (!mounted) return;
      _showError('Error saving profile: $e');
    } finally {
      if (mounted) {
        setState(() => _isSubmitting = false);
      }
    }
  }

  void _showSearchablePickerSheet({
    required String title,
    required List<String> options,
    required String currentValue,
    required ValueChanged<String> onSelected,
  }) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _SearchablePickerSheet(
        title: title,
        options: options,
        currentValue: currentValue,
        onSelected: onSelected,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_loadFailed) {
      return Scaffold(
        appBar: AppBar(),
        body: Center(
          child: OutlinedButton(
            onPressed: () {
              setState(() {
                _loadFailed = false;
                _isLoadingProfile = true;
              });
              _loadExistingProfile();
            },
            child: const Text('Cannot load profile. Retry'),
          ),
        ),
      );
    }
    if (_isLoadingProfile) {
      return Scaffold(
        backgroundColor: neutralBg,
        appBar: _buildHeader(),
        body: const Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              CircularProgressIndicator(color: primaryNavy),
              SizedBox(height: 16),
              Text(
                'Loading your profile...',
                style: TextStyle(
                  fontFamily: 'Plus Jakarta Sans',
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                  color: textMuted,
                ),
              ),
            ],
          ),
        ),
      );
    }

    return Scaffold(
      backgroundColor: neutralBg,
      appBar: _buildHeader(),
      body: SafeArea(
        child: Column(
          children: [
            _buildProgressBar(),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
              decoration: BoxDecoration(
                color: Colors.white,
                border: Border(
                  bottom: BorderSide(color: slateBorder.withValues(alpha: 0.45)),
                ),
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Expanded(
                    child: _draftMessage != null
                        ? Row(
                            children: [
                              Icon(
                                _draftMessage!.contains('saved')
                                    ? Icons.check_circle_outline_rounded
                                    : Icons.error_outline_rounded,
                                size: 15,
                                color: _draftMessage!.contains('saved')
                                    ? const Color(0xFF15803D)
                                    : Colors.redAccent,
                              ),
                              const SizedBox(width: 6),
                              Flexible(
                                child: Text(
                                  _draftMessage!,
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                    color: _draftMessage!.contains('saved')
                                        ? const Color(0xFF15803D)
                                        : Colors.redAccent,
                                  ),
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            ],
                          )
                        : const Text(
                            'Optional fields — progress can be saved anytime',
                            style: TextStyle(fontSize: 11.5, color: textSoft),
                            overflow: TextOverflow.ellipsis,
                          ),
                  ),
                  TextButton.icon(
                    onPressed: _isSubmitting || _draftSaving ? null : _saveDraft,
                    style: TextButton.styleFrom(
                      foregroundColor: primaryNavy,
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                      minimumSize: Size.zero,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    icon: const Icon(Icons.save_outlined, size: 16),
                    label: Text(
                      AppStrings.tr('draft'),
                      style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
                    ),
                  ),
                ],
              ),
            ),
            Expanded(
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 760),
                  child: SingleChildScrollView(
                controller: _formScrollController,
                physics: const BouncingScrollPhysics(),
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 16,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (_currentStep == 1) _buildStep1PersonalDetails(),
                    if (_currentStep == 2) _buildStep2ResidenceDetails(),
                    if (_currentStep == 3) _buildStep3OccupationStudy(),
                    if (_currentStep == 4) ...[
                      _buildStepHeader(
                        badge: 'Step 4 of 5: Special Eligibility',
                        title: AppStrings.tr('special_eligibility_title'),
                        subtitle:
                            'Share only what you want us to use for matching.',
                      ),
                      const SizedBox(height: 16),
                      Material(
                        color: _consent
                            ? const Color(0xFFEFF4FF)
                            : Colors.white,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(8),
                          side: BorderSide(
                            color: _consent ? primaryNavy : slateBorder,
                            width: _consent ? 1.5 : 1.0,
                          ),
                        ),
                        child: SwitchListTile(
                          activeThumbColor: primaryNavy,
                          title: const Text(
                            'Include optional social and disability details',
                            style: TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w700,
                              color: primaryNavyDark,
                            ),
                          ),
                          subtitle: const Text(
                            'Only share these for matching. Switch off to omit them.',
                            style: TextStyle(fontSize: 11.5, color: textSoft),
                          ),
                          value: _consent,
                          onChanged: (v) => setState(() {
                            _consent = v;
                            _primarySubmissionSaved = false;
                            if (!v) {
                              _socialCategory = '';
                              _casteCertStatus = '';
                              _pwdStatus = '';
                              _minorityStatus = '';
                              _incomeCertStatus = '';
                              _disabilityPctController.clear();
                            }
                          }),
                        ),
                      ),
                      if (!_consent && _serverHasPwdPct) ...[
                        const SizedBox(height: 10),
                        Container(
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: const Color(0xFFFFFBEB),
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(color: const Color(0xFFFDE68A)),
                          ),
                          child: const Row(
                            children: [
                              Icon(Icons.info_outline_rounded, size: 18, color: Color(0xFFD97706)),
                              SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  'Sensitive fields are hidden and omitted from this submission. Note: a previously saved disability percentage on the server remains stored because backend field deletion is not supported, and will not be reactivated or used while consent is off.',
                                  style: TextStyle(fontSize: 11.5, color: Color(0xFF92400E)),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                      if (_consent) ...[
                        const SizedBox(height: 20),
                        _buildStep4SpecialEligibility(),
                      ],
                    ],
                    if (_currentStep == 5) _buildStep5DocumentsReview(),
                    const SizedBox(height: 16),
                  ],
                ),
                  ),
                ),
              ),
            ),
            _buildBottomActionBar(),
          ],
        ),
      ),
    );
  }

  void _showFormLanguageDialog() {
    final langs = AppPreferences.supportedLanguages;
    showModalBottomSheet(
      context: context,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      backgroundColor: Colors.white,
      builder: (ctx) {
        final currentLang = AppPreferences.instance.currentLanguage;
        return SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Padding(
                padding: EdgeInsets.all(16.0),
                child: Text(
                  'Select Language / भाषा चुनें',
                  style: TextStyle(
                    fontFamily: 'Plus Jakarta Sans',
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                    color: primaryNavyDark,
                  ),
                ),
              ),
              const Divider(height: 1),
              Expanded(
                child: ListView.builder(
                  shrinkWrap: true,
                  itemCount: langs.length,
                  itemBuilder: (ctx, i) {
                    final l = langs[i];
                    final isSel = l == currentLang;
                    return ListTile(
                      title: Text(
                        l,
                        style: TextStyle(
                          fontFamily: 'Plus Jakarta Sans',
                          fontWeight: isSel ? FontWeight.w700 : FontWeight.w500,
                          color: isSel ? primaryNavy : textMain,
                        ),
                      ),
                      trailing: isSel
                          ? const Icon(
                              Icons.check_circle_rounded,
                              color: primaryNavy,
                            )
                          : null,
                      onTap: () async {
                        Navigator.pop(ctx);
                        final auth = ClerkAuthService.instance;
                        await AppPreferences.instance.setLanguage(
                          l,
                          email: auth.userEmail,
                          clerkUserId: auth.clerkUserId,
                        );
                        if (mounted) {
                          setState(() {});
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              content: Text('✓ Language set to $l'),
                              backgroundColor: primaryNavy,
                              behavior: SnackBarBehavior.floating,
                              duration: const Duration(seconds: 1),
                            ),
                          );
                        }
                      },
                    );
                  },
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  // APP BAR
  PreferredSizeWidget _buildHeader() {
    final curLang = AppPreferences.instance.currentLanguage;
    final langLabel = curLang == 'English' ? 'EN | हिं' : curLang;

    return AppBar(
      elevation: 0.5,
      backgroundColor: Colors.white,
      leading: IconButton(
        icon: const Icon(Icons.arrow_back, color: primaryNavyDark),
        onPressed: _prevStep,
      ),
      titleSpacing: 0,
      title: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(6),
            decoration: BoxDecoration(
              color: primaryNavy.withValues(alpha: 0.08),
              borderRadius: BorderRadius.circular(8),
            ),
            child: const Icon(
              Icons.account_balance,
              size: 20,
              color: primaryNavy,
            ),
          ),
          const SizedBox(width: 10),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                'SchemeSathi',
                style: const TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                  color: primaryNavyDark,
                ),
              ),
              Text(
                'Step $_currentStep of 5',
                style: const TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w500,
                  color: textSoft,
                ),
              ),
            ],
          ),
        ],
      ),
      actions: [
        GestureDetector(
          onTap: _showFormLanguageDialog,
          child: Container(
            margin: const EdgeInsets.symmetric(vertical: 12, horizontal: 16),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            decoration: BoxDecoration(
              border: Border.all(color: slateBorder),
              borderRadius: BorderRadius.circular(6),
              color: Colors.white,
            ),
            child: Center(
              child: Text(
                langLabel,
                style: const TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  color: textMain,
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  // PROGRESS BAR
  Widget _buildProgressBar() {
    final double percent = _currentStep / 5.0;
    return Column(
      children: [
        LinearProgressIndicator(
          value: percent,
          minHeight: 4,
          backgroundColor: slateBorder.withValues(alpha: 0.4),
          valueColor: const AlwaysStoppedAnimation<Color>(primaryNavy),
        ),
      ],
    );
  }

  // BOTTOM NAVIGATION BAR
  Widget _buildBottomActionBar() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: BoxDecoration(
        color: Colors.white,
        border: Border(
          top: BorderSide(color: slateBorder.withValues(alpha: 0.6)),
        ),
      ),
      child: Row(
        children: [
          if (_currentStep > 1) ...[
            Expanded(
              flex: 1,
              child: OutlinedButton(
                onPressed: _prevStep,
                style: OutlinedButton.styleFrom(
                  side: const BorderSide(color: slateBorder),
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(8),
                  ),
                ),
                child: Text(
                  AppStrings.tr('back'),
                  style: const TextStyle(
                    color: textMain,
                    fontWeight: FontWeight.w600,
                    fontSize: 14,
                  ),
                ),
              ),
            ),
            const SizedBox(width: 12),
          ],
          Expanded(
            flex: 2,
            child: ElevatedButton(
              onPressed: _isSubmitting ? null : _nextStep,
              style: ElevatedButton.styleFrom(
                backgroundColor: primaryNavy,
                padding: const EdgeInsets.symmetric(vertical: 14),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(8),
                ),
                elevation: 0,
              ),
              child: _isSubmitting
                  ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        valueColor: AlwaysStoppedAnimation<Color>(Colors.white),
                      ),
                    )
                  : Text(
                      _currentStep == 5
                          ? AppStrings.tr('submit')
                          : AppStrings.tr('next'),
                      style: const TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.w700,
                        fontSize: 14,
                      ),
                    ),
            ),
          ),
        ],
      ),
    );
  }

  // =========================================================================
  // STEP 1: PERSONAL DETAILS
  // =========================================================================
  Widget _buildStep1PersonalDetails() {
    final computedAge = _calculateAgeFromDob();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _buildStepHeader(
          badge: 'Step 1 of 5: ${AppStrings.tr('personal_details_title')}',
          title: AppStrings.tr('personal_details_title'),
          subtitle:
              'Enter personal details for age and eligibility qualification.',
        ),
        const SizedBox(height: 20),

        // Full Legal Name
        _buildFieldLabel('Preferred name (optional)', required: false),
        const SizedBox(height: 4),
        const Text(
          'A nickname is enough. Leave blank if you prefer.',
          style: TextStyle(fontSize: 12, color: textSoft),
        ),
        const SizedBox(height: 8),
        _buildTextField(
          controller: _fullNameController,
          hint: 'e.g., Rahul Sharma',
          prefixIcon: Icons.person_outline,
        ),
        const SizedBox(height: 20),

        // Date of Birth
        _buildFieldLabel('Date of Birth', required: false),
        const SizedBox(height: 4),
        const Text(
          'Used to determine age-specific scheme eligibility (e.g., youth, senior citizen programs).',
          style: TextStyle(fontSize: 12, color: textSoft),
        ),
        const SizedBox(height: 8),
        InkWell(
          onTap: () => _selectDateOfBirth(context),
          borderRadius: BorderRadius.circular(8),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: slateBorder),
            ),
            child: Row(
              children: [
                const Icon(
                  Icons.calendar_month_rounded,
                  color: primaryNavy,
                  size: 20,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    _dobController.text.trim().isNotEmpty
                        ? _dobController.text.trim()
                        : 'Select Date of Birth (DD / MM / YYYY)',
                    style: TextStyle(
                      fontSize: 14,
                      color: _dobController.text.trim().isNotEmpty
                          ? textMain
                          : textSoft,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
                if (_dobController.text.trim().isNotEmpty)
                  IconButton(
                    tooltip: 'Clear date of birth',
                    icon: const Icon(Icons.close_rounded, size: 18, color: textSoft),
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(),
                    onPressed: () => setState(() => _dobController.clear()),
                  ),
                const SizedBox(width: 6),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: primaryNavy.withValues(alpha: 0.08),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: const Text(
                    'Pick Date',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      color: primaryNavy,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        if (computedAge != null) ...[
          const SizedBox(height: 8),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            decoration: BoxDecoration(
              color: const Color(0xFFECFDF5),
              borderRadius: BorderRadius.circular(6),
              border: Border.all(color: const Color(0xFFA7F3D0)),
            ),
            child: Text(
              'Calculated age from DOB: $computedAge years',
              style: const TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
                color: Color(0xFF065F46),
              ),
            ),
          ),
        ],
        const SizedBox(height: 20),

        // Gender selection
        _buildFieldLabel('Gender', required: false),
        const SizedBox(height: 4),
        const Text(
          'Select gender as recorded on your government-issued identity.',
          style: TextStyle(fontSize: 12, color: textSoft),
        ),
        const SizedBox(height: 10),
        Column(
          children: [
            ('Male', Icons.male_rounded),
            ('Female', Icons.female_rounded),
            ('Transgender', Icons.transgender_rounded),
            ('Other', Icons.person_outline_rounded),
          ].map((entry) {
            final gender = entry.$1;
            final icon = entry.$2;
            final isSelected = _selectedGender == gender;
            return Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: InkWell(
                onTap: () => setState(
                  () => _selectedGender = isSelected ? '' : gender,
                ),
                borderRadius: BorderRadius.circular(8),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 12,
                  ),
                  decoration: BoxDecoration(
                    color: isSelected ? primaryNavy : Colors.white,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(
                      color: isSelected ? primaryNavy : slateBorder,
                    ),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        icon,
                        color: isSelected ? Colors.white : primaryNavy,
                        size: 20,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          gender,
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                            color: isSelected ? Colors.white : textMain,
                          ),
                        ),
                      ),
                      Icon(
                        isSelected
                            ? Icons.check_circle
                            : Icons.radio_button_off,
                        color: isSelected ? Colors.white : textSoft,
                        size: 20,
                      ),
                    ],
                  ),
                ),
              ),
            );
          }).toList(),
        ),
        const SizedBox(height: 16),

        // Marital Status
        _buildFieldLabel('Marital Status', required: false),
        const SizedBox(height: 4),
        const Text(
          'Determines eligibility for dependent, family pension, and household benefits.',
          style: TextStyle(fontSize: 12, color: textSoft),
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children:
              [
                'Never Married',
                'Married',
                'Widowed',
                'Divorced / Separated',
                'Prefer Not to Disclose',
              ].map((status) {
                final isSelected = _selectedMaritalStatus == status;
                return ChoiceChip(
                  label: Text(status),
                  selected: isSelected,
                  onSelected: (val) => setState(
                    () => _selectedMaritalStatus = val ? status : '',
                  ),
                  selectedColor: primaryNavy,
                  backgroundColor: Colors.white,
                  labelStyle: TextStyle(
                    color: isSelected ? Colors.white : textMain,
                    fontWeight: FontWeight.w600,
                    fontSize: 12,
                  ),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(8),
                    side: BorderSide(
                      color: isSelected ? primaryNavy : slateBorder,
                    ),
                  ),
                );
              }).toList(),
        ),
        const SizedBox(height: 24),

        _buildPrivacyNotice(),
      ],
    );
  }

  // =========================================================================
  // STEP 2: RESIDENCE DETAILS
  // =========================================================================
  Widget _buildStep2ResidenceDetails() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _buildStepHeader(
          badge: 'Step 2 of 5: Residence Details',
          title: 'Citizen Entitlements',
          subtitle: 'Enter location and residential status to determine regional entitlement criteria.',
        ),
        const SizedBox(height: 20),

        // Searchable State Picker
        _buildFieldLabel('State / Union Territory', required: false),
        const SizedBox(height: 8),
        InkWell(
          onTap: () => _showSearchablePickerSheet(
            title: 'Select State / Union Territory',
            options: _statesList,
            currentValue: _selectedState,
            onSelected: (val) {
              setState(() {
                _selectedState = val;
                _selectedDistrict = '';
                _otherDistrictController.clear();
                _selectedTehsil = '';
                _tehsilController.clear();
              });
            },
          ),
          borderRadius: BorderRadius.circular(8),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: slateBorder),
            ),
            child: Row(
              children: [
                const Icon(Icons.map_outlined, color: primaryNavy, size: 18),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    _selectedState.isNotEmpty
                        ? _selectedState
                        : 'Search & choose state (optional)',
                    style: TextStyle(
                      fontSize: 13.5,
                      color: _selectedState.isNotEmpty ? textMain : textSoft,
                      fontWeight: _selectedState.isNotEmpty
                          ? FontWeight.w600
                          : FontWeight.w400,
                    ),
                  ),
                ),
                const Icon(Icons.search_rounded, color: textSoft, size: 18),
              ],
            ),
          ),
        ),
        const SizedBox(height: 20),

        // Searchable District Picker
        _buildFieldLabel(
          'District / City (Filtered by State)',
          required: false,
        ),
        const SizedBox(height: 4),
        const Text(
          'Search & select a district, or choose "Other" to enter manually.',
          style: TextStyle(fontSize: 12, color: textSoft),
        ),
        const SizedBox(height: 8),
        InkWell(
          onTap: () => _showSearchablePickerSheet(
            title: _selectedState.isNotEmpty
                ? 'Districts in $_selectedState'
                : 'Select District / City',
            options: _currentDistricts,
            currentValue: _selectedDistrict,
            onSelected: (val) {
              setState(() {
                _selectedDistrict = val;
                if (val != 'Other') _otherDistrictController.clear();
                _selectedTehsil = '';
                _tehsilController.clear();
              });
            },
          ),
          borderRadius: BorderRadius.circular(8),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: slateBorder),
            ),
            child: Row(
              children: [
                const Icon(Icons.location_on_outlined, color: primaryNavy, size: 18),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    _selectedDistrict.isNotEmpty
                        ? _selectedDistrict
                        : 'Search & choose district (optional)',
                    style: TextStyle(
                      fontSize: 13.5,
                      color: _selectedDistrict.isNotEmpty ? textMain : textSoft,
                      fontWeight: _selectedDistrict.isNotEmpty
                          ? FontWeight.w600
                          : FontWeight.w400,
                    ),
                  ),
                ),
                const Icon(Icons.search_rounded, color: textSoft, size: 18),
              ],
            ),
          ),
        ),

        // If "Other" is chosen, reveal custom District / City text input
        if (_selectedDistrict == 'Other') ...[
          const SizedBox(height: 12),
          _buildFieldLabel('Enter District / City Name ', required: false),
          const SizedBox(height: 6),
          _buildTextField(
            controller: _otherDistrictController,
            hint: 'e.g., Your District or Municipal City in $_selectedState',
            prefixIcon: Icons.location_on_outlined,
          ),
        ],
        const SizedBox(height: 20),

        // Tehsil / Block (Searchable selector where available, or optional input)
        _buildFieldLabel('Tehsil / Block / Sub-district (Optional)'),
        const SizedBox(height: 8),
        if (_currentTehsils.isNotEmpty) ...[
          InkWell(
            onTap: () => _showSearchablePickerSheet(
              title: 'Select Tehsil / Block in $_selectedDistrict',
              options: [..._currentTehsils, 'Other'],
              currentValue: _selectedTehsil,
              onSelected: (val) => setState(() {
                _selectedTehsil = val;
                if (val != 'Other') _tehsilController.text = val;
              }),
            ),
            borderRadius: BorderRadius.circular(8),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: slateBorder),
              ),
              child: Row(
                children: [
                  const Icon(Icons.location_city_outlined, color: primaryNavy, size: 18),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      _selectedTehsil.isNotEmpty
                          ? _selectedTehsil
                          : 'Choose tehsil / block (optional)',
                      style: TextStyle(
                        fontSize: 13.5,
                        color: _selectedTehsil.isNotEmpty ? textMain : textSoft,
                        fontWeight: _selectedTehsil.isNotEmpty
                            ? FontWeight.w600
                            : FontWeight.w400,
                      ),
                    ),
                  ),
                  const Icon(Icons.arrow_drop_down_rounded, color: textSoft),
                ],
              ),
            ),
          ),
          if (_selectedTehsil == 'Other') ...[
            const SizedBox(height: 10),
            _buildTextField(
              controller: _tehsilController,
              hint: 'Enter Tehsil / Block name',
              prefixIcon: Icons.location_city_outlined,
            ),
          ],
        ] else
          _buildTextField(
            controller: _tehsilController,
            hint: 'Leave blank if not sure',
            prefixIcon: Icons.location_city_outlined,
          ),
        const SizedBox(height: 20),

        // Area Type
        _buildFieldLabel('Area Type ', required: false),
        const SizedBox(height: 10),
        _buildRadioCard(
          title: 'Rural',
          desc: 'Village / Gram Panchayat',
          icon: Icons.landscape_outlined,
          value: 'rural',
          groupValue: _selectedAreaType,
          onChanged: (v) => setState(() => _selectedAreaType = v!),
        ),
        _buildRadioCard(
          title: 'Urban',
          desc: 'City / Town / Nagar Nigam / Palika',
          icon: Icons.location_city,
          value: 'urban',
          groupValue: _selectedAreaType,
          onChanged: (v) => setState(() => _selectedAreaType = v!),
        ),
        _buildRadioCard(
          title: 'Not Sure / Peri-Urban',
          desc: 'Suburban fringe, census town, or undetermined',
          icon: Icons.help_outline,
          value: 'peri_urban',
          groupValue: _selectedAreaType,
          onChanged: (v) => setState(() => _selectedAreaType = v!),
        ),
        const SizedBox(height: 20),

        // Domicile status
        _buildFieldLabel('State Domicile Certificate (Niwas Praman Patra)'),
        const SizedBox(height: 10),
        _buildRadioCard(
          title: 'Yes (Available)',
          desc: 'I have my certificate',
          icon: Icons.verified_outlined,
          value: 'yes',
          groupValue: _selectedDomicileStatus,
          onChanged: (v) => setState(() => _selectedDomicileStatus = v!),
        ),
        _buildRadioCard(
          title: 'Applied / In Progress',
          desc: 'Applied via Lok Seva Kendra or Tehsil office',
          icon: Icons.pending_actions_outlined,
          value: 'in_progress',
          groupValue: _selectedDomicileStatus,
          onChanged: (v) => setState(() => _selectedDomicileStatus = v!),
        ),
        _buildRadioCard(
          title: 'Do not have',
          desc: 'Check the scheme for accepted alternatives',
          icon: Icons.cancel_outlined,
          value: 'no',
          groupValue: _selectedDomicileStatus,
          onChanged: (v) => setState(() => _selectedDomicileStatus = v!),
        ),
        const SizedBox(height: 16),

        // Local Residence Outside Native State (Explicit Yes / No / Unanswered)
        _buildFieldLabel(
          'Are you currently residing outside your native domicile state? (Optional)',
        ),
        const SizedBox(height: 4),
        const Text(
          'Leave unselected if unsure or not applicable. Choose Yes or No only if applicable.',
          style: TextStyle(fontSize: 12, color: textSoft),
        ),
        const SizedBox(height: 10),
        _buildRadioCard(
          title: 'Yes, residing outside native state',
          desc: 'I have a current local residence outside my native domicile state',
          icon: Icons.transfer_within_a_station_rounded,
          value: 'yes',
          groupValue: _localResidenceOutside == null
              ? ''
              : (_localResidenceOutside! ? 'yes' : 'no'),
          onChanged: (v) => setState(() {
            _localResidenceOutside = _localResidenceOutside == true ? null : true;
          }),
        ),
        _buildRadioCard(
          title: 'No, residing in my native state',
          desc: 'I live in the same state as my native domicile',
          icon: Icons.home_outlined,
          value: 'no',
          groupValue: _localResidenceOutside == null
              ? ''
              : (_localResidenceOutside! ? 'yes' : 'no'),
          onChanged: (v) => setState(() {
            _localResidenceOutside =
                _localResidenceOutside == false ? null : false;
          }),
        ),
        const SizedBox(height: 16),
      ],
    );
  }

  // =========================================================================
  // STEP 3: OCCUPATION & STUDY
  // =========================================================================
  Widget _buildStep3OccupationStudy() {
    final occupations = [
      {
        'title': 'Student',
        'desc': 'Enrolled in school or higher ed',
        'icon': Icons.school_outlined,
      },
      {
        'title': 'Salaried Employee',
        'desc': 'Formal or private payroll',
        'icon': Icons.badge_outlined,
      },
      {
        'title': 'Self-Employed',
        'desc': 'Independent trade / freelance',
        'icon': Icons.handyman_outlined,
      },
      {
        'title': 'Business Owner',
        'desc': 'MSME, shop, registered firm',
        'icon': Icons.storefront_outlined,
      },
      {
        'title': 'Farmer',
        'desc': 'Cultivator or tenant farmer',
        'icon': Icons.agriculture_outlined,
      },
      {
        'title': 'Daily Wage / Labor',
        'desc': 'Manual or casual worker',
        'icon': Icons.engineering_outlined,
      },
      {
        'title': 'Unemployed',
        'desc': 'Seeking job or skilling',
        'icon': Icons.search_outlined,
      },
      {
        'title': 'Homemaker',
        'desc': 'Household care provider',
        'icon': Icons.home_outlined,
      },
      {
        'title': 'Retired / Pensioner',
        'desc': 'Senior / pension beneficiary',
        'icon': Icons.elderly_outlined,
      },
      {
        'title': 'Not Sure / Other',
        'desc': 'Unlisted, uncertain, or mixed',
        'icon': Icons.more_horiz_outlined,
      },
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _buildStepHeader(
          badge: 'Step 3 of 5: Occupation & Education',
          title: 'Current Occupation & Enrolment',
          subtitle: 'Select your current occupation to reveal category-specific qualification questions.',
        ),
        const SizedBox(height: 20),

        _buildFieldLabel('Primary Occupation', required: false),
        const SizedBox(height: 10),
        GridView.builder(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: 2,
            crossAxisSpacing: 10,
            mainAxisSpacing: 10,
            childAspectRatio: 1.45,
          ),
          itemCount: occupations.length,
          itemBuilder: (context, i) {
            final occ = occupations[i];
            final title = occ['title'] as String;
            final isSelected = _selectedOccupation == title;
            return InkWell(
              onTap: () => setState(() {
                final next = isSelected ? '' : title;
                _selectedOccupation = next;
                if (next != 'Student') {
                  _studyLevel = '';
                  _selectedCourse = '';
                  _institutionType = '';
                  _schoolCollegeController.clear();
                }
                if (next != 'Farmer') _farmerLandStatus = '';
                if (next != 'Salaried Employee') _employmentSector = '';
                if (next != 'Business Owner' && next != 'Self-Employed') {
                  _businessStatus = '';
                }
              }),
              borderRadius: BorderRadius.circular(8),
              child: Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: isSelected ? primaryNavy : Colors.white,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(
                    color: isSelected ? primaryNavy : slateBorder,
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(
                      occ['icon'] as IconData,
                      color: isSelected ? Colors.white : primaryNavy,
                      size: 22,
                    ),
                    const SizedBox(height: 6),
                    Text(
                      title,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                        color: isSelected ? Colors.white : textMain,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 2),
                    Text(
                      occ['desc'] as String,
                      style: TextStyle(
                        fontSize: 10,
                        color: isSelected ? Colors.white70 : textSoft,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
            );
          },
        ),
        const SizedBox(height: 24),

        // Conditional Farmer Fields (Never assume land ownership)
        if (_selectedOccupation == 'Farmer') ...[
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: slateBorder),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Row(
                  children: [
                    Icon(Icons.agriculture_outlined, color: primaryNavy, size: 20),
                    SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Agricultural Activity & Land Status (Optional)',
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w700,
                          color: primaryNavyDark,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                const Text(
                  'Do you own agricultural land, lease/cultivate land, or work on a farm? We never assume land ownership.',
                  style: TextStyle(fontSize: 12, color: textSoft),
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    'Own agricultural land',
                    'Leased / Tenant cultivator',
                    'Sharecropper / Farm worker',
                    'Not sure / Prefer not to say',
                  ].map((status) {
                    final isSel = _farmerLandStatus == status;
                    return ChoiceChip(
                      label: Text(status),
                      selected: isSel,
                      onSelected: (val) => setState(
                        () => _farmerLandStatus = val ? status : '',
                      ),
                      selectedColor: primaryNavy,
                      backgroundColor: Colors.white,
                      labelStyle: TextStyle(
                        color: isSel ? Colors.white : textMain,
                        fontWeight: FontWeight.w600,
                        fontSize: 11.5,
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(6),
                        side: BorderSide(
                          color: isSel ? primaryNavy : slateBorder,
                        ),
                      ),
                    );
                  }).toList(),
                ),
                const SizedBox(height: 10),
                const Text(
                  'Applicable farmer & land records can be declared in Step 5.',
                  style: TextStyle(fontSize: 11.5, color: textMuted),
                ),
              ],
            ),
          ),
          const SizedBox(height: 20),
        ],

        // Conditional Salaried Employment Sector
        if (_selectedOccupation == 'Salaried Employee') ...[
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: slateBorder),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Row(
                  children: [
                    Icon(Icons.badge_outlined, color: primaryNavy, size: 20),
                    SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Employment Type (Optional)',
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w700,
                          color: primaryNavyDark,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    'Government / PSU',
                    'Private Formal',
                    'Contract / Temporary',
                    'Prefer not to say',
                  ].map((sector) {
                    final isSel = _employmentSector == sector;
                    return ChoiceChip(
                      label: Text(sector),
                      selected: isSel,
                      onSelected: (val) => setState(
                        () => _employmentSector = val ? sector : '',
                      ),
                      selectedColor: primaryNavy,
                      backgroundColor: Colors.white,
                      labelStyle: TextStyle(
                        color: isSel ? Colors.white : textMain,
                        fontWeight: FontWeight.w600,
                        fontSize: 11.5,
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(6),
                        side: BorderSide(
                          color: isSel ? primaryNavy : slateBorder,
                        ),
                      ),
                    );
                  }).toList(),
                ),
              ],
            ),
          ),
          const SizedBox(height: 20),
        ],

        // Conditional Business / Self-Employed Details
        if (_selectedOccupation == 'Business Owner' ||
            _selectedOccupation == 'Self-Employed') ...[
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: slateBorder),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Row(
                  children: [
                    Icon(Icons.storefront_outlined, color: primaryNavy, size: 20),
                    SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Enterprise & Work Profile (Optional)',
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w700,
                          color: primaryNavyDark,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    'Registered MSME / Udyam',
                    'Small Shop / Street Vendor',
                    'Home-based / Freelance',
                    'Planning to Start / Skip',
                  ].map((status) {
                    final isSel = _businessStatus == status;
                    return ChoiceChip(
                      label: Text(status),
                      selected: isSel,
                      onSelected: (val) => setState(
                        () => _businessStatus = val ? status : '',
                      ),
                      selectedColor: primaryNavy,
                      backgroundColor: Colors.white,
                      labelStyle: TextStyle(
                        color: isSel ? Colors.white : textMain,
                        fontWeight: FontWeight.w600,
                        fontSize: 11.5,
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(6),
                        side: BorderSide(
                          color: isSel ? primaryNavy : slateBorder,
                        ),
                      ),
                    );
                  }).toList(),
                ),
              ],
            ),
          ),
          const SizedBox(height: 20),
        ],

        // Conditional Student Fields (never asks personal salary)
        if (_selectedOccupation == 'Student') ...[
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: slateBorder),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: const [
                    Icon(Icons.school, color: primaryNavy, size: 20),
                    SizedBox(width: 8),
                    Text(
                      'Student & Education Details',
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                        color: primaryNavyDark,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),

                _buildFieldLabel('Where are you studying?'),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children:
                      [
                        'School',
                        'College / University',
                        'ITI / Polytechnic',
                      ].map((lvl) {
                        final isSel = _studyLevel == lvl;
                        return ChoiceChip(
                          label: Text(lvl),
                          selected: isSel,
                          onSelected: (val) {
                            if (val) {
                              setState(() {
                                _studyLevel = lvl;
                                final courses = _currentCourses;
                                if (!courses.contains(_selectedCourse)) {
                                  _selectedCourse = '';
                                }
                              });
                            }
                          },
                          selectedColor: primaryNavy,
                          backgroundColor: Colors.white,
                          labelStyle: TextStyle(
                            color: isSel ? Colors.white : textMain,
                            fontWeight: FontWeight.w600,
                            fontSize: 11,
                          ),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(6),
                            side: BorderSide(
                              color: isSel ? primaryNavy : slateBorder,
                            ),
                          ),
                        );
                      }).toList(),
                ),
                const SizedBox(height: 16),

                _buildFieldLabel(
                  'Current Class / Course (Filtered by Education Level)',
                ),
                const SizedBox(height: 4),
                Text(
                  _studyLevel.isNotEmpty
                      ? 'Showing eligible courses for $_studyLevel.'
                      : 'Choose study level above or pick a course.',
                  style: const TextStyle(fontSize: 12, color: textSoft),
                ),
                const SizedBox(height: 8),
                InkWell(
                  onTap: () => _showSearchablePickerSheet(
                    title: 'Select Class / Course',
                    options: _currentCourses,
                    currentValue: _selectedCourse,
                    onSelected: (val) => setState(() => _selectedCourse = val),
                  ),
                  borderRadius: BorderRadius.circular(8),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: slateBorder),
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            _selectedCourse.isNotEmpty
                                ? _selectedCourse
                                : 'Search & select class or course',
                            style: TextStyle(
                              fontSize: 12.5,
                              color: _selectedCourse.isNotEmpty ? textMain : textSoft,
                              fontWeight: _selectedCourse.isNotEmpty
                                  ? FontWeight.w600
                                  : FontWeight.w400,
                            ),
                          ),
                        ),
                        const Icon(Icons.search_rounded, color: textSoft, size: 18),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 16),

                _buildFieldLabel('Institution Type'),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: ['Government', 'Government-aided', 'Private'].map((
                    inst,
                  ) {
                    final isSel = _institutionType == inst;
                    return ChoiceChip(
                      label: Text(inst),
                      selected: isSel,
                      onSelected: (val) => setState(
                        () => _institutionType = val ? inst : '',
                      ),
                      selectedColor: primaryNavy,
                      backgroundColor: Colors.white,
                      labelStyle: TextStyle(
                        color: isSel ? Colors.white : textMain,
                        fontWeight: FontWeight.w600,
                        fontSize: 11,
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(6),
                        side: BorderSide(
                          color: isSel ? primaryNavy : slateBorder,
                        ),
                      ),
                    );
                  }).toList(),
                ),
                const SizedBox(height: 16),

                _buildFieldLabel('School or College Name (Optional)'),
                const SizedBox(height: 8),
                _buildTextField(
                  controller: _schoolCollegeController,
                  hint: 'Enter institute name or leave blank',
                  prefixIcon: Icons.account_balance_outlined,
                ),
              ],
            ),
          ),
          const SizedBox(height: 20),
        ],

        // Annual Family / Household Income & Household Size Card
        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: slateBorder),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Icon(Icons.currency_rupee_rounded, color: primaryNavy, size: 20),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      _selectedOccupation == 'Student'
                          ? 'Family / Household Income & Household Size'
                          : 'Annual Household Income & Household Size',
                      style: const TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                        color: primaryNavyDark,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Text(
                _selectedOccupation == 'Student'
                    ? 'Ask only family/household income for scholarship ceilings (personal student salary is not requested).'
                    : 'Choose a household income bracket or enter an approximate annual figure in rupees if required.',
                style: const TextStyle(fontSize: 12, color: textSoft),
              ),
              const SizedBox(height: 14),
              _buildFieldLabel('Household income range (optional)'),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: _incomeBrackets.map((bracket) {
                  final isSel = _selectedIncomeBracket == bracket;
                  return ChoiceChip(
                    label: Text(bracket),
                    selected: isSel,
                    onSelected: (val) => setState(() {
                      _selectedIncomeBracket = val ? bracket : '';
                      if (val) {
                        // Never mix a selected bracket / Prefer Not to Say with a stale exact figure
                        _income.clear();
                      }
                      _primarySubmissionSaved = false;
                    }),
                    selectedColor: primaryNavy,
                    backgroundColor: Colors.white,
                    labelStyle: TextStyle(
                      color: isSel ? Colors.white : textMain,
                      fontWeight: FontWeight.w600,
                      fontSize: 11.5,
                    ),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(6),
                      side: BorderSide(
                        color: isSel ? primaryNavy : slateBorder,
                      ),
                    ),
                  );
                }).toList(),
              ),
              if (_selectedIncomeBracket.isNotEmpty &&
                  _selectedIncomeBracket != 'Prefer Not to Say') ...[
                const SizedBox(height: 8),
                const Text(
                  'Range selected without assuming an exact figure. Schemes with strict rupee cut-offs may ask for an exact figure or remain provisional.',
                  style: TextStyle(fontSize: 11, color: accentBlue),
                ),
              ],
              const SizedBox(height: 14),
              _buildFieldLabel(
                'Exact annual household income in ₹ (optional, for numeric limits)',
              ),
              const SizedBox(height: 6),
              _buildTextField(
                controller: _income,
                hint: 'e.g., 180000 (leave blank if using bracket or unsure)',
                prefixIcon: Icons.currency_rupee_rounded,
                keyboardType: TextInputType.number,
                onChanged: (val) {
                  if (val.trim().isNotEmpty && _selectedIncomeBracket.isNotEmpty) {
                    setState(() {
                      _selectedIncomeBracket = '';
                      _primarySubmissionSaved = false;
                    });
                  }
                },
              ),
              const SizedBox(height: 14),
              _buildFieldLabel('Household size (optional)'),
              const SizedBox(height: 6),
              _buildTextField(
                controller: _household,
                hint: 'e.g., 4',
                prefixIcon: Icons.groups_outlined,
                keyboardType: TextInputType.number,
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),

        // Sathi Insight note
        Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: accentBlue.withValues(alpha: 0.06),
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: accentBlue.withValues(alpha: 0.2)),
          ),
          child: const Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.info_outline, color: accentBlue, size: 20),
              SizedBox(width: 10),
              Expanded(
                child: Text(
                  'Tip: Ensure your income aligns with your official Tehsildar Income Certificate (Niwas/Aay Praman Patra) when applicable.',
                  style: TextStyle(fontSize: 12, color: primaryNavyDark),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  // =========================================================================
  // STEP 4: SPECIAL ELIGIBILITY
  // =========================================================================
  Widget _buildStep4SpecialEligibility() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [

        // Social Category Choice Chips (single-tap, optional & toggleable)
        _buildFieldLabel('Social Category', required: false),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: _categoriesList.map((c) {
            final isSelected = _socialCategory == c;
            return ChoiceChip(
              label: Text(c),
              selected: isSelected,
              onSelected: (selected) {
                setState(() {
                  _socialCategory = selected ? c : '';
                  if (!selected ||
                      c == 'General (Unreserved)' ||
                      c == 'Not Sure / General / Unspecified') {
                    _casteCertStatus = '';
                  }
                });
              },
              selectedColor: primaryNavy,
              backgroundColor: Colors.white,
              labelStyle: TextStyle(
                color: isSelected ? Colors.white : textMain,
                fontWeight: FontWeight.w600,
                fontSize: 12,
              ),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(8),
                side: BorderSide(
                  color: isSelected ? primaryNavy : slateBorder,
                ),
              ),
            );
          }).toList(),
        ),
        const SizedBox(height: 20),

        // Conditional on Affirmative Category
        if (_socialCategory.isNotEmpty &&
            _socialCategory != 'General (Unreserved)' &&
            _socialCategory != 'Not Sure / General / Unspecified') ...[
          _buildFieldLabel(
            'Caste / Category Certificate Status',
            required: false,
          ),
          const SizedBox(height: 4),
          Text(
            'State-issued certificate for $_socialCategory quota / fee exemptions.',
            style: const TextStyle(fontSize: 12, color: textSoft),
          ),
          const SizedBox(height: 10),
          _buildRadioCard(
            title: 'Yes (Available)',
            desc: 'I have this certificate',
            icon: Icons.check_circle_outline,
            value: 'Yes (Available)',
            groupValue: _casteCertStatus,
            onChanged: (v) => setState(() => _casteCertStatus = v!),
          ),
          _buildRadioCard(
            title: 'Application Pending',
            desc: 'Application submitted at Tehsil or CSC center',
            icon: Icons.pending_actions_outlined,
            value: 'Application Pending',
            groupValue: _casteCertStatus,
            onChanged: (v) => setState(() => _casteCertStatus = v!),
          ),
          _buildRadioCard(
            title: 'No',
            desc: 'Do not possess this certificate',
            icon: Icons.cancel_outlined,
            value: 'No',
            groupValue: _casteCertStatus,
            onChanged: (v) => setState(() => _casteCertStatus = v!),
          ),
          _buildRadioCard(
            title: 'Not Sure / Don\'t Know',
            desc: 'Need guidance to check or apply if matched',
            icon: Icons.help_outline,
            value: 'Not Sure / Don\'t Know',
            groupValue: _casteCertStatus,
            onChanged: (v) => setState(() => _casteCertStatus = v!),
          ),
          const SizedBox(height: 20),
        ],

        // Person with Disability (PwD)
        _buildFieldLabel('Person with Disability (PwD) (Optional)'),
        const SizedBox(height: 4),
        const Text(
          'Select \'Yes\' if applicable for accessible education aids, assistive equipment grants, or disability pension quotas.',
          style: TextStyle(fontSize: 12, color: textSoft),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children:
              [
                'Yes',
                'No',
                'Not Sure / Assessment Pending',
                'Prefer Not to Disclose',
              ].map((status) {
                final isSel = _pwdStatus == status;
                return ChoiceChip(
                  label: Text(status),
                  selected: isSel,
                  onSelected: (val) => setState(() {
                    _pwdStatus = val ? status : '';
                    if (_pwdStatus != 'Yes') {
                      _disabilityPctController.clear();
                    }
                  }),
                  selectedColor: primaryNavy,
                  backgroundColor: Colors.white,
                  labelStyle: TextStyle(
                    color: isSel ? Colors.white : textMain,
                    fontWeight: FontWeight.w600,
                    fontSize: 12,
                  ),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(8),
                    side: BorderSide(color: isSel ? primaryNavy : slateBorder),
                  ),
                );
              }).toList(),
        ),
        if (_pwdStatus == 'Yes') ...[
          const SizedBox(height: 12),
          _buildFieldLabel('Disability Percentage % (Optional)'),
          const SizedBox(height: 6),
          _buildTextField(
            controller: _disabilityPctController,
            hint: 'e.g., 40 (leave blank if unsure)',
            prefixIcon: Icons.accessible_rounded,
            keyboardType: TextInputType.number,
          ),
        ],
        const SizedBox(height: 20),

        // Minority Community Status
        _buildFieldLabel('Minority Community Status (Optional)'),
        const SizedBox(height: 4),
        const Text(
          'Select \'Yes\' if you belong to a recognized minority group for designated education and business schemes.',
          style: TextStyle(fontSize: 12, color: textSoft),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: ['Yes', 'No', 'Not Sure', 'Prefer Not to Disclose'].map((
            status,
          ) {
            final isSel = _minorityStatus == status;
            return ChoiceChip(
              label: Text(status),
              selected: isSel,
              onSelected: (val) => setState(
                () => _minorityStatus = val ? status : '',
              ),
              selectedColor: primaryNavy,
              backgroundColor: Colors.white,
              labelStyle: TextStyle(
                color: isSel ? Colors.white : textMain,
                fontWeight: FontWeight.w600,
                fontSize: 12,
              ),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(8),
                side: BorderSide(color: isSel ? primaryNavy : slateBorder),
              ),
            );
          }).toList(),
        ),
        const SizedBox(height: 20),

        // Income Certificate Status
        _buildFieldLabel('Income Certificate Status (Optional)'),
        const SizedBox(height: 10),
        _buildRadioCard(
          title: 'Yes (Available & Valid)',
          desc: 'Revenue officer or Tehsildar issued certificate',
          icon: Icons.check_circle_outline,
          value: 'Yes (Available & Valid)',
          groupValue: _incomeCertStatus,
          onChanged: (v) => setState(() => _incomeCertStatus = v!),
        ),
        _buildRadioCard(
          title: 'Application Pending',
          desc: 'Submitted application at portal or service center',
          icon: Icons.pending_actions_outlined,
          value: 'Application Pending',
          groupValue: _incomeCertStatus,
          onChanged: (v) => setState(() => _incomeCertStatus = v!),
        ),
        _buildRadioCard(
          title: 'No',
          desc: 'I do not currently hold an income certificate',
          icon: Icons.cancel_outlined,
          value: 'No',
          groupValue: _incomeCertStatus,
          onChanged: (v) => setState(() => _incomeCertStatus = v!),
        ),
        _buildRadioCard(
          title: 'Not Sure / Don\'t Know',
          desc: 'Will need guidance to apply if matched',
          icon: Icons.help_outline,
          value: 'Not Sure / Don\'t Know',
          groupValue: _incomeCertStatus,
          onChanged: (v) => setState(() => _incomeCertStatus = v!),
        ),
      ],
    );
  }

  // =========================================================================
  // STEP 5: DOCUMENTS & REVIEW
  // =========================================================================
  static const Map<String, String> _reviewFieldLabels = {
    'full_name': 'Preferred Name',
    'dob': 'Date of Birth',
    'gender': 'Gender',
    'marital_status': 'Marital Status',
    'state': 'State / Union Territory',
    'district': 'District / City',
    'tehsil': 'Tehsil / Block',
    'area_type': 'Area Type',
    'domicile_status': 'State Domicile Certificate',
    'local_residence_outside': 'Residing Outside Native State',
    'household_size': 'Household Size',
    'occupation': 'Primary Occupation',
    'study_level': 'Education Level',
    'education_course': 'Current Class / Course',
    'institution_type': 'Institution Type',
    'school_or_college_name': 'School / College Name',
    'annual_income': 'Annual Household Income',
    'social_category': 'Social Category',
    'caste_certificate_status': 'Caste Certificate Status',
    'pwd_status': 'Person with Disability (PwD)',
    'minority_status': 'Minority Community Status',
    'income_certificate_status': 'Income Certificate Status',
  };

  Widget _buildStep5DocumentsReview() {
    final docGroups = DocumentCatalog.buildFormGroups(
      occupation: _selectedOccupation,
      stateName: _selectedState,
      previewSuggestions: _documents,
      savedDocuments: _selectedDocuments,
    );
    final allSelectableNames = [
      for (final group in docGroups)
        for (final item in group.items) item.name,
    ];
    final declaredDocs = DocumentCatalog.normalizeList(
      _selectedDocuments,
      stateName: _selectedState,
    );
    final stateConfig = StateDocumentRegistry.configForState(_selectedState);
    final conflicts = _detectDeclarationConflicts();
    final hasIncomeCertChecked = DocumentCatalog.containsDocument(
      declaredDocs,
      'Income Certificate',
      stateName: _selectedState,
    );
    final missingHouseholdIncome = _income.text.trim().isEmpty &&
        (_selectedIncomeBracket.isEmpty ||
            _selectedIncomeBracket == 'Prefer Not to Say');
    final hasUdidChecked = DocumentCatalog.containsDocument(
      declaredDocs,
      'UDID Card',
      stateName: _selectedState,
    );
    final data = _formData().toJson();
    final reviewEntries = <MapEntry<String, dynamic>>[
      ...data.entries.where((item) {
        if (['email', 'clerk_user_id', 'language', 'documents'].contains(item.key)) {
          return false;
        }
        final val = item.value;
        if (val == null) return false;
        if (val == false) return item.key == 'local_residence_outside';
        return val.toString().trim().isNotEmpty;
      }),
      if (_selectedOccupation == 'Farmer' && _farmerLandStatus.isNotEmpty)
        MapEntry('Agricultural Status', _farmerLandStatus),
      if (_selectedOccupation == 'Salaried Employee' && _employmentSector.isNotEmpty)
        MapEntry('Employment Sector', _employmentSector),
      if ((_selectedOccupation == 'Business Owner' ||
              _selectedOccupation == 'Self-Employed') &&
          _businessStatus.isNotEmpty)
        MapEntry('Enterprise Status', _businessStatus),
      if (_consent &&
          _pwdStatus == 'Yes' &&
          _disabilityPctController.text.trim().isNotEmpty)
        MapEntry('Disability Percentage', '${_disabilityPctController.text.trim()}%'),
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _buildStepHeader(
          badge: 'Step 5 of 5: Documents & Review',
          title: AppStrings.tr('available_docs_title'),
          subtitle:
              'Declare the documents you currently possess. No uploads, scans, or ID numbers are needed.',
        ),
        const SizedBox(height: 16),

        // Info Banner
        Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: const Color(0xFFEFF4FF),
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: const Color(0xFFCBDDF8)),
          ),
          child: const Row(
            children: [
              Icon(Icons.info_outline, color: accentBlue, size: 20),
              SizedBox(width: 10),
              Expanded(
                child: Text(
                  'Self-declared only. Leaving any document unchecked will never reject you — uncertain items remain provisional.',
                  style: TextStyle(fontSize: 12, color: primaryNavyDark),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),

        if (stateConfig != null && !stateConfig.hasStateSpecificFamilyDocuments) ...[
          Container(
            margin: const EdgeInsets.only(bottom: 12),
            padding: const EdgeInsets.all(11),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: slateBorder),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Icon(Icons.public_outlined, color: primaryNavy, size: 18),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '${stateConfig.stateName}: ${stateConfig.guidanceNote}',
                    style: const TextStyle(fontSize: 11.5, color: textMuted),
                  ),
                ),
              ],
            ),
          ),
        ],

        // Controls bar: count & select/clear all
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 8,
          runSpacing: 8,
          children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              decoration: BoxDecoration(
                color: primaryNavy.withValues(alpha: 0.08),
                borderRadius: BorderRadius.circular(6),
              ),
              child: Text(
                'Selected Documents: ${declaredDocs.length}',
                style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: primaryNavy,
                ),
              ),
            ),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextButton(
                  onPressed: () {
                    setState(() {
                      _selectedDocuments.addAll(allSelectableNames);
                      _primarySubmissionSaved = false;
                    });
                  },
                  child: Text(
                    AppStrings.tr('select_all'),
                    style: const TextStyle(fontSize: 12),
                  ),
                ),
                TextButton(
                  onPressed: () {
                    setState(() {
                      _selectedDocuments.clear();
                      _primarySubmissionSaved = false;
                    });
                  },
                  child: Text(
                    AppStrings.tr('clear_all'),
                    style: const TextStyle(fontSize: 12, color: Colors.redAccent),
                  ),
                ),
              ],
            ),
          ],
        ),
        const SizedBox(height: 12),

        // Expandable Document Category Cards (4 core + state + farmer + dynamic groups)
        for (final group in docGroups)
          Padding(
            padding: const EdgeInsets.only(bottom: 14),
            child: Material(
              color: Colors.white,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(8),
                side: const BorderSide(color: slateBorder),
              ),
              clipBehavior: Clip.antiAlias,
              child: ExpansionTile(
                initiallyExpanded: group.id == 'identity' ||
                    group.id == 'residence' ||
                    group.id == 'state_specific' ||
                    group.id == 'agriculture' ||
                    group.id == 'additional' ||
                    group.items.any((item) =>
                        DocumentCatalog.containsDocument(_selectedDocuments, item.name, stateName: _selectedState) ||
                        DocumentCatalog.containsDocument(_documents, item.name, stateName: _selectedState)),
                shape: const Border(),
                leading: Container(
                  width: 36,
                  height: 36,
                  decoration: BoxDecoration(
                    color: primaryNavy.withValues(alpha: 0.08),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Icon(group.icon, color: primaryNavy, size: 19),
                ),
                title: Text(
                  group.title,
                  style: const TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                    color: primaryNavyDark,
                  ),
                ),
                subtitle: Text(
                  '${group.subtitle} (${group.items.where((it) => DocumentCatalog.containsDocument(_selectedDocuments, it.name, stateName: _selectedState)).length}/${group.items.length} selected)',
                  style: const TextStyle(fontSize: 11, color: textSoft),
                ),
                children: [
                  if (group.infoNote != null)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                      child: Text(
                        group.infoNote!,
                        style: const TextStyle(fontSize: 11.5, color: textMuted),
                      ),
                    ),
                  ...group.items.map((item) {
                  final isChecked = DocumentCatalog.containsDocument(
                    _selectedDocuments,
                    item.name,
                    stateName: _selectedState,
                  );
                  final isSuggested = DocumentCatalog.containsDocument(
                    _documents,
                    item.name,
                    stateName: _selectedState,
                  );
                  return CheckboxListTile(
                    value: isChecked,
                    activeColor: primaryNavy,
                    onChanged: (on) => setState(() {
                      _primarySubmissionSaved = false;
                      if (on == true) {
                        _selectedDocuments.add(item.name);
                      } else {
                        _selectedDocuments.removeWhere(
                          (d) =>
                              DocumentCatalog.canonicalName(d, stateName: _selectedState)
                                  .toLowerCase() ==
                              item.name.toLowerCase(),
                        );
                      }
                    }),
                    title: Row(
                      children: [
                        Icon(
                          item.icon,
                          size: 18,
                          color: isChecked ? primaryNavy : textSoft,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            item.name,
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: isChecked ? FontWeight.w700 : FontWeight.w600,
                              color: textMain,
                            ),
                          ),
                        ),
                        if (isSuggested && item.tag != 'SUGGESTED') ...[
                          const SizedBox(width: 6),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: const Color(0xFFEFF4FF),
                              borderRadius: BorderRadius.circular(4),
                            ),
                            child: const Text(
                              'SUGGESTED',
                              style: TextStyle(
                                fontSize: 9,
                                fontWeight: FontWeight.w700,
                                color: accentBlue,
                              ),
                            ),
                          ),
                        ],
                        const SizedBox(width: 6),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: const Color(0xFFF1F5F9),
                            borderRadius: BorderRadius.circular(4),
                          ),
                          child: Text(
                            item.tag,
                            style: const TextStyle(
                              fontSize: 9,
                              fontWeight: FontWeight.w700,
                              color: textSoft,
                            ),
                          ),
                        ),
                      ],
                    ),
                    subtitle: Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            item.description,
                            style: const TextStyle(fontSize: 11, color: textSoft),
                          ),
                          if (item.guidanceUrl != null)
                            Padding(
                              padding: const EdgeInsets.only(top: 4),
                              child: InkWell(
                                onTap: () => _openGuidanceUrl(item.guidanceUrl!),
                                child: Text(
                                  item.sourceReviewDate != null
                                      ? 'Official reference (reviewed ${item.sourceReviewDate}) ↗'
                                      : 'Official document portal ↗',
                                  style: const TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w600,
                                    color: accentBlue,
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                    controlAffinity: ListTileControlAffinity.leading,
                  );
                }),
                ],
              ),
            ),
          ),

        // Progressive Contextual Follow-ups (triggered when relevant doc checked & attribute missing; never asks doc numbers)
        if (hasIncomeCertChecked && missingHouseholdIncome) ...[
          Container(
            margin: const EdgeInsets.only(bottom: 12),
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: const Color(0xFFF8FAFC),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: const Color(0xFFCBDDF8)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Income Certificate selected — optional annual household income',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: primaryNavyDark,
                  ),
                ),
                const SizedBox(height: 4),
                const Text(
                  'Providing your approximate household income helps income-threshold schemes match accurately. Never enter certificate numbers.',
                  style: TextStyle(fontSize: 11.5, color: textSoft),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: _incomeBrackets
                      .where((b) => b != 'Prefer Not to Say')
                      .map(
                        (bracket) => ChoiceChip(
                          label: Text(bracket),
                          selected: _selectedIncomeBracket == bracket,
                          onSelected: (sel) => setState(() {
                            _selectedIncomeBracket = sel ? bracket : '';
                            if (sel) _income.clear();
                            _primarySubmissionSaved = false;
                          }),
                          selectedColor: primaryNavy,
                          backgroundColor: Colors.white,
                          labelStyle: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                            color: _selectedIncomeBracket == bracket
                                ? Colors.white
                                : textMain,
                          ),
                        ),
                      )
                      .toList(),
                ),
              ],
            ),
          ),
        ],

        if (hasUdidChecked &&
            _consent &&
            _pwdStatus == 'Yes' &&
            _disabilityPctController.text.trim().isEmpty) ...[
          Container(
            margin: const EdgeInsets.only(bottom: 12),
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: const Color(0xFFF8FAFC),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: const Color(0xFFCBDDF8)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'UDID Card selected — optional disability percentage',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: primaryNavyDark,
                  ),
                ),
                const SizedBox(height: 4),
                const Text(
                  'Some disability schemes check minimum percentage (e.g., 40%+). Never enter your UDID number.',
                  style: TextStyle(fontSize: 11.5, color: textSoft),
                ),
                const SizedBox(height: 8),
                _buildTextField(
                  controller: _disabilityPctController,
                  hint: 'e.g., 40 (optional)',
                  prefixIcon: Icons.accessible_rounded,
                  keyboardType: TextInputType.number,
                ),
              ],
            ),
          ),
        ],

        // Contradiction Resolution Card (Bug 8D)
        if (conflicts.isNotEmpty) ...[
          Container(
            margin: const EdgeInsets.only(bottom: 14),
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: const Color(0xFFFFFBEB),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: const Color(0xFFF59E0B)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Row(
                  children: [
                    Icon(Icons.warning_amber_rounded, color: Color(0xFFD97706), size: 20),
                    SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Resolve Conflicting Certificate Declarations',
                        style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w700,
                          color: Color(0xFF92400E),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                for (final c in conflicts) ...[
                  Text(
                    c.reason,
                    style: const TextStyle(fontSize: 12, color: Color(0xFF78350F)),
                  ),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: [
                      OutlinedButton(
                        onPressed: c.onKeepStatusUncheckDoc,
                        child: Text(
                          'Keep "${c.statusLabel}" & uncheck ${c.docName}',
                          style: const TextStyle(fontSize: 11.5),
                        ),
                      ),
                      ElevatedButton(
                        style: ElevatedButton.styleFrom(
                          backgroundColor: primaryNavy,
                          foregroundColor: Colors.white,
                        ),
                        onPressed: c.onMarkAvailable,
                        child: Text(
                          'Mark ${c.docName} as Available',
                          style: const TextStyle(fontSize: 11.5),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                ],
              ],
            ),
          ),
        ],

        // Partial submission failure retry banner (Bug 8F)
        if (_partialUpdateFailed) ...[
          Container(
            margin: const EdgeInsets.only(bottom: 12),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: const Color(0xFFFEF2F2),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: const Color(0xFFFECACA)),
            ),
            child: Row(
              children: [
                const Icon(Icons.error_outline_rounded, size: 18, color: Color(0xFFDC2626)),
                const SizedBox(width: 8),
                const Expanded(
                  child: Text(
                    'Core profile was saved, but additional preferences failed to sync. Retry without creating a duplicate submission.',
                    style: TextStyle(fontSize: 12, color: Color(0xFF991B1B)),
                  ),
                ),
                TextButton(
                  onPressed: _isSubmitting ? null : _submitForm,
                  child: Text(AppStrings.tr('retry')),
                ),
              ],
            ),
          ),
        ],

        // ── Inline Document Preview Failure Retry Banner ──
        if (_docsFailed) ...[
          Container(
            margin: const EdgeInsets.only(bottom: 12),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              color: const Color(0xFFFEF2F2),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: const Color(0xFFFECACA)),
            ),
            child: Row(
              children: [
                const Icon(Icons.error_outline_rounded, size: 16, color: Color(0xFFDC2626)),
                const SizedBox(width: 8),
                const Expanded(
                  child: Text(
                    'Personalized document preview could not load. You can still declare any document above.',
                    style: TextStyle(fontSize: 12, color: Color(0xFF991B1B)),
                  ),
                ),
                TextButton(
                  onPressed: _loadDocuments,
                  child: const Text('Retry'),
                ),
              ],
            ),
          ),
        ],

        // Styled Review Summary Card
        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: slateBorder),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Icon(
                    Icons.fact_check_outlined,
                    color: primaryNavy,
                    size: 18,
                  ),
                  const SizedBox(width: 8),
                  Text(
                    label('review'),
                    style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                      color: primaryNavyDark,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              if (reviewEntries.isEmpty && declaredDocs.isEmpty)
                const Text(
                  'No optional details entered yet. You can save now and update your profile anytime.',
                  style: TextStyle(fontSize: 12, color: textSoft),
                )
              else ...[
                ...reviewEntries.map(
                  (item) => Padding(
                    padding: const EdgeInsets.symmetric(vertical: 5),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        SizedBox(
                          width: 140,
                          child: Text(
                            _reviewFieldLabels[item.key] ??
                                item.key.replaceAll('_', ' '),
                            style: const TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: textSoft,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            _formatReviewValue(item.value),
                            style: const TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                              color: textMain,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                if (declaredDocs.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const SizedBox(
                        width: 140,
                        child: Text(
                          'Declared Documents',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: textSoft,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Wrap(
                          spacing: 6,
                          runSpacing: 6,
                          children: declaredDocs
                              .map(
                                (doc) => Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 8,
                                    vertical: 3,
                                  ),
                                  decoration: BoxDecoration(
                                    color: const Color(0xFFEFF4FF),
                                    borderRadius: BorderRadius.circular(6),
                                  ),
                                  child: Text(
                                    doc,
                                    style: const TextStyle(
                                      fontSize: 11.5,
                                      fontWeight: FontWeight.w600,
                                      color: primaryNavy,
                                    ),
                                  ),
                                ),
                              )
                              .toList(),
                        ),
                      ),
                    ],
                  ),
                ],
              ],
              const Divider(height: 20, color: Color(0xFFE2E8F0)),
              const Text(
                'Saving this profile does not submit an application. You can edit it later.',
                style: TextStyle(fontSize: 11.5, color: textMuted),
              ),
            ],
          ),
        ),
      ],
    );
  }

  String _formatReviewValue(dynamic value) {
    if (value == true) return 'Yes';
    if (value == false) return 'No';
    final raw = value.toString().trim();
    return switch (raw) {
      'yes' => 'Yes',
      'no' => 'No',
      'in_progress' => 'Applied / In Progress',
      _ => raw,
    };
  }

  Future<void> _openGuidanceUrl(String rawUrl) async {
    final uri = Uri.tryParse(rawUrl);
    if (uri != null &&
        uri.scheme == 'https' &&
        (uri.host.endsWith('.gov.in') || uri.host.endsWith('.nic.in'))) {
      if (await launchUrl(uri, mode: LaunchMode.externalApplication)) return;
    }
    if (mounted) {
      _showError('Official reference link unavailable.');
    }
  }

  Future<void> _loadDocuments() async {
    final reqId = ++_docsRequestId;
    if (mounted && _docsFailed) setState(() => _docsFailed = false);
    try {
      final res = await FormService.request(
        '/documents/preview',
        post: _formData().toJson(),
      );
      if (mounted && reqId == _docsRequestId) {
        setState(() {
          _documents = DocumentCatalog.normalizeList(
            res['documents'] as List? ?? const [],
            stateName: _selectedState,
          );
          _docsFailed = false;
        });
      }
    } catch (_) {
      if (mounted && reqId == _docsRequestId) {
        setState(() => _docsFailed = true);
        _showError('Could not load document requirements.');
      }
    }
  }

  Widget _buildStepHeader({
    required String badge,
    required String title,
    required String subtitle,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
          decoration: BoxDecoration(
            color: primaryNavy.withValues(alpha: 0.08),
            borderRadius: BorderRadius.circular(4),
          ),
          child: Text(
            badge,
            style: const TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w700,
              color: primaryNavy,
            ),
          ),
        ),
        const SizedBox(height: 8),
        Text(
          title,
          style: const TextStyle(
            fontSize: 20,
            fontWeight: FontWeight.w800,
            color: textMain,
            letterSpacing: -0.3,
          ),
        ),
        const SizedBox(height: 4),
        Text(subtitle, style: const TextStyle(fontSize: 13, color: textMuted)),
      ],
    );
  }

  Widget _buildFieldLabel(String label, {bool required = false}) {
    return Text(
      label,
      style: const TextStyle(
        fontSize: 13,
        fontWeight: FontWeight.w700,
        color: textMain,
      ),
    );
  }

  Widget _buildTextField({
    required TextEditingController controller,
    required String hint,
    IconData? prefixIcon,
    TextInputType? keyboardType,
    ValueChanged<String>? onChanged,
  }) {
    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: slateBorder),
      ),
      child: TextField(
        controller: controller,
        keyboardType: keyboardType,
        onChanged: onChanged,
        style: const TextStyle(fontSize: 14, color: textMain),
        decoration: InputDecoration(
          isDense: true,
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 12,
            vertical: 12,
          ),
          border: InputBorder.none,
          hintText: hint,
          hintStyle: const TextStyle(color: textSoft, fontSize: 13),
          prefixIcon: prefixIcon != null
              ? Icon(prefixIcon, color: textSoft, size: 20)
              : null,
        ),
      ),
    );
  }

  Widget _buildRadioCard({
    required String title,
    required String desc,
    required IconData icon,
    required String value,
    required String groupValue,
    required ValueChanged<String?> onChanged,
  }) {
    final bool isSelected = value == groupValue;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: InkWell(
        onTap: () => onChanged(value),
        borderRadius: BorderRadius.circular(8),
        child: Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: isSelected ? const Color(0xFFEFF4FF) : Colors.white,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(
              color: isSelected ? primaryNavy : slateBorder,
              width: isSelected ? 1.5 : 1.0,
            ),
          ),
          child: Row(
            children: [
              // ignore: deprecated_member_use
              Radio<String>(
                value: value,
                // ignore: deprecated_member_use
                groupValue: groupValue,
                activeColor: primaryNavy,
                // ignore: deprecated_member_use
                onChanged: onChanged,
              ),
              const SizedBox(width: 4),
              Icon(icon, color: isSelected ? primaryNavy : textSoft, size: 20),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                        color: isSelected ? primaryNavyDark : textMain,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      desc,
                      style: const TextStyle(fontSize: 11, color: textSoft),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildPrivacyNotice() {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: slateBorder),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: const [
          Icon(Icons.shield_outlined, color: primaryNavy, size: 20),
          SizedBox(width: 10),
          Expanded(
            child: Text(
              'Answers are optional. Saved profiles and drafts are stored on the server. Anyone using this browser can access the guest profile until logout.',
              style: TextStyle(fontSize: 11, color: textMuted),
            ),
          ),
        ],
      ),
    );
  }
}

class _SearchablePickerSheet extends StatefulWidget {
  final String title;
  final List<String> options;
  final String currentValue;
  final ValueChanged<String> onSelected;

  const _SearchablePickerSheet({
    required this.title,
    required this.options,
    required this.currentValue,
    required this.onSelected,
  });

  @override
  State<_SearchablePickerSheet> createState() => _SearchablePickerSheetState();
}

class _SearchablePickerSheetState extends State<_SearchablePickerSheet> {
  final TextEditingController _searchCtrl = TextEditingController();

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final query = _searchCtrl.text.trim().toLowerCase();
    final filtered = query.isEmpty
        ? widget.options
        : widget.options
              .where((o) => o.toLowerCase().contains(query))
              .toList();
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 680, maxHeight: 540),
          child: Material(
            color: Colors.white,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
            clipBehavior: Clip.antiAlias,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const SizedBox(height: 10),
                Container(
                  width: 40,
                  height: 4,
                  decoration: BoxDecoration(
                    color: Colors.grey.shade300,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 14, 12, 8),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          widget.title,
                          style: const TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w800,
                            color: Color(0xFF071B30),
                          ),
                        ),
                      ),
                      if (widget.currentValue.isNotEmpty)
                        TextButton(
                          onPressed: () {
                            Navigator.pop(context);
                            widget.onSelected('');
                          },
                          child: const Text('Clear'),
                        ),
                      IconButton(
                        icon: const Icon(Icons.close_rounded),
                        onPressed: () => Navigator.pop(context),
                      ),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 20),
                  child: TextField(
                    controller: _searchCtrl,
                    onChanged: (_) => setState(() {}),
                    decoration: InputDecoration(
                      hintText: 'Type to search...',
                      prefixIcon: const Icon(Icons.search_rounded, size: 20),
                      isDense: true,
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                Expanded(
                  child: filtered.isEmpty
                      ? const Center(
                          child: Text(
                            'No matching option found.',
                            style: TextStyle(color: Color(0xFF64748B)),
                          ),
                        )
                      : ListView.separated(
                          itemCount: filtered.length,
                          separatorBuilder: (_, _) => const Divider(height: 1),
                          itemBuilder: (_, idx) {
                            final item = filtered[idx];
                            final isSel = item == widget.currentValue;
                            return ListTile(
                              title: Text(
                                item,
                                style: TextStyle(
                                  fontWeight: isSel
                                      ? FontWeight.w700
                                      : FontWeight.w500,
                                  color: isSel
                                      ? const Color(0xFF0D2A4A)
                                      : const Color(0xFF0F172A),
                                ),
                              ),
                              trailing: isSel
                                  ? const Icon(
                                      Icons.check_circle_rounded,
                                      color: Color(0xFF0D2A4A),
                                    )
                                  : null,
                              onTap: () {
                                Navigator.pop(context);
                                widget.onSelected(item);
                              },
                            );
                          },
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
